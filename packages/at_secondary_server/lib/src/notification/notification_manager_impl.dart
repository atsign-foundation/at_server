import 'dart:async';
import 'dart:math' show min;

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:at_secondary/src/notification/monitor_sink.dart';
import 'package:at_secondary/src/notification/notification_key_length.dart';
import 'package:at_secondary/src/notification/notify_connection_pool.dart';
import 'package:at_secondary/src/notification/reserved_namespace.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/telemetry/notification_telemetry.dart';
import 'package:at_secondary/src/utils/logging_util.dart';
import 'package:at_secondary/src/utils/record_locks.dart';
import 'package:at_server_spec/at_server_spec.dart'
    show AtConnectionMetaData, InboundConnection;
import 'package:at_utils/at_utils.dart' show AtSignLogger;
import 'package:meta/meta.dart';

class NotificationManager {
  final Atsign atSign;

  final AtNotificationKeystore _notifStore;

  @visibleForTesting
  AtNotificationKeystore get notifStore => _notifStore;

  final NotifyConnectionsPool _notifyConnectionsPool;

  @visibleForTesting
  NotifyConnectionsPool get notifyConnectionsPool => _notifyConnectionsPool;

  /// Held by each update, update:meta and delete of a record while it runs.
  final RecordLocks recordLocks = RecordLocks();

  /// Where what becomes of notifications is reported.
  final NotificationTelemetry telemetry;

  final AtSignLogger logger = AtSignLogger(' NotificationManager ');

  bool _closed = false;

  bool get closed => _closed;

  @visibleForTesting
  Map<Atsign, PerAtSignNotifSender> senders = {};

  @visibleForTesting
  final StreamController<AtNotification> sent = StreamController.broadcast();

  /// How often expired ephemeral notifications are dropped from memory.
  @visibleForTesting
  static Duration ephemeralSweepInterval = const Duration(seconds: 30);

  /// Ephemeral notifications, held in memory and never in the store, until
  /// they expire.
  final Map<String, AtNotification> _ephemeral = {};

  /// Ids of queued notifications whose expiry the client set.
  final Set<String> _explicitExpiry = {};

  Timer? _ephemeralSweep;

  /// How long a notification.received report waits for its live pushes.
  @visibleForTesting
  static Duration livePushTimeout = const Duration(seconds: 10);

  /// Each monitor connection's one feed.
  final Map<InboundConnection, MonitorSink> _monitors = {};

  /// notification.received reports still waiting for their pushes.
  final Set<LivePushReport> _pendingReports = {};

  /// The zone the manager was created in, where its reports wait and are
  /// sent, rather than in the zone of the connection that delivered the
  /// notification.
  final Zone _zone = Zone.current;

  /// Telemetry is off unless [telemetry] is given.
  NotificationManager(
      this.atSign, this._notifStore, this._notifyConnectionsPool,
      {NotificationTelemetry? telemetry})
      : telemetry = telemetry ?? NotificationTelemetry();

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    for (final MonitorSink sink in _monitors.values.toList()) {
      sink.close();
    }
    _monitors.clear();
    await Future.wait(
        [for (final LivePushReport report in _pendingReports) report.done]);
    _ephemeralSweep?.cancel();
    _ephemeral.clear();
    _explicitExpiry.clear();

    for (final s in senders.values) {
      await s.close();
    }

    await sent.close();
  }

  /// Makes [sink] its connection's only monitor feed and returns the feed it
  /// replaces, which still writes what it had already queued.
  MonitorSink? addMonitor(MonitorSink sink) {
    if (closed) {
      throw StateError('Closed');
    }
    final MonitorSink? previous = _monitors[sink.connection];
    _monitors[sink.connection] = sink;
    return previous;
  }

  /// Ends [connection]'s monitor feed, if it has one and, when [only] is
  /// given, that feed is [only].
  void removeMonitor(InboundConnection connection, {MonitorSink? only}) {
    final MonitorSink? current = _monitors[connection];
    if (current == null || (only != null && !identical(current, only))) {
      return;
    }
    _monitors.remove(connection);
    current.close();
  }

  /// How many connections have a monitor feed.
  @visibleForTesting
  int get monitorCount => _monitors.length;

  /// How many notifications wait in the monitor feeds.
  @visibleForTesting
  int get queuedPushes => _monitors.values
      .fold(0, (int sum, MonitorSink sink) => sum + sink.queued);

  /// How many notification.received reports have not been sent yet.
  @visibleForTesting
  int get pendingReportCount => _pendingReports.length;

  /// Completes once every monitor feed has settled what it was handed.
  @visibleForTesting
  Future<void> get monitorsIdle =>
      Future.wait([for (final MonitorSink sink in _monitors.values) sink.idle]);

  /// Enqueue notification to send to either another atSign, or ourselves
  ///
  /// Note that this does not persist the notification. A received
  /// notification is reported when [report] is true.
  void enqueue(AtNotification n, {bool report = false}) {
    if (closed) {
      throw StateError('Closed');
    }

    if (logger.isLoggable('info')) {
      logger.info('enqueue ${n.id} (${n.notification})');
    }
    switch (n.type) {
      case NotificationType.sent:
        if (n.toAtSign?.toAtsign() == atSign) {
          String s = 'notificationType "sent" but toAtsign ${n.toAtSign}'
              ' is the same as our atSign $atSign';
          logger.severe(s);
          throw StateError(s);
        }
        if (n.fromAtSign != atSign) {
          String s = 'notificationType "sent" but fromAtsign ${n.fromAtSign}'
              ' is not the same as our atSign $atSign';
          logger.severe(s);
          throw StateError(s);
        }
        final String? reserved = _reservedNamespaceOfSent(n);
        if (reserved != null) {
          String s = 'notificationType "sent" but notification ${n.id} uses'
              ' reserved namespace ${sanitiseForLogging(reserved)}';
          logger.severe(s);
          throw StateError(s);
        }
        sent.add(n); // Useful for testing only
        // We are sending this notification to another atSign
        getPerAtSignNotifSender(n.toAtSign!.toAtsign()).notifs.add(n);
        break;

      case NotificationType.received:
        // We have received from another atSign
        _pushToMonitors(n, report: report ? _startReport(n) : null);
        break;
      case NotificationType.self:
        if ((n.toAtSign ?? atSign) != atSign) {
          String s = 'notificationType "self" but toAtsign ${n.toAtSign}'
              ' is not our atSign $atSign';
          logger.severe(s);
          throw StateError(s);
        }
        // We are sending this notification to ourselves (other clients)
        _pushToMonitors(n);
        break;
      case null:
        throw InvalidSyntaxException('Notification type is required');
    }
  }

  /// Persists the notification, or holds it only in memory when
  /// [ephemeral], and calls [enqueue]. [explicitExpiry] marks an expiry the
  /// client set, which is forwarded as given to atServers that take it.
  ///
  /// A notification for another atSign that this atSign's gate does not reach
  /// is dropped, neither held nor sent.
  Future<void> notify(AtNotification n,
      {bool ephemeral = false,
      bool explicitExpiry = false,
      bool reportReceived = false}) async {
    if (closed) {
      throw StateError('Closed');
    }

    final String? reserved = _reservedNamespaceOfSent(n);
    if (reserved != null) {
      logger.warning('Not queuing notification ${n.id} for ${n.toAtSign}:'
          ' it uses reserved namespace ${sanitiseForLogging(reserved)}');
      return;
    }
    if (n.type == NotificationType.sent &&
        !_gatekeeper.admits(n.notification ?? '', n.toAtSign!.toAtsign())) {
      logger.warning('Not queuing notification ${n.id}'
          ' (${sanitiseForLogging(n.notification ?? '')}) for ${n.toAtSign}:'
          " this atSign's gate does not reach it there");
      return;
    }

    // `id` is non-null by construction — AtNotificationBuilder defaults it
    // to a fresh Uuid v4.
    if (ephemeral) {
      _ephemeral[n.id!] = n;
      _ephemeralSweep ??=
          Timer.periodic(ephemeralSweepInterval, (_) => _sweepEphemeral());
    } else {
      await _notifStore.put(n.id!, n);
    }
    if (explicitExpiry && n.type == NotificationType.sent) {
      _explicitExpiry.add(n.id!);
    }

    // Queue it for delivery
    enqueue(n, report: reportReceived);
  }

  // NOTE the list of feeds is taken synchronously, so each notification goes
  // to each connection's one feed exactly once.
  void _pushToMonitors(AtNotification n, {LivePushReport? report}) {
    for (final MonitorSink sink in _monitors.values.toList()) {
      final int counted = report?.counted ?? 0;
      try {
        sink.push(n, report: report);
      } catch (e, st) {
        // NOTE one feed's failure neither stops the rest nor reaches the
        // sender, since the notification is already held.
        final AtConnectionMetaData metaData = sink.connection.metaData;
        final String who = metaData is InboundConnectionMetadata
            ? describeInboundConnection(metaData)
            : 'session ${metaData.sessionID}';
        logger.severe('$e while handing notification ${n.id}'
            ' (${sanitiseForLogging(n.notification ?? '')}) to the monitor'
            ' feed of $who\n$st');
        report?.abandon(counted);
      }
    }
    report?.seal();
  }

  // NOTE no notification for another atSign, which is what a sent one is,
  // uses a reserved namespace.
  static String? _reservedNamespaceOfSent(AtNotification n) =>
      n.type == NotificationType.sent
          ? reservedNamespaceOfNotification(n.notification ?? '')
          : null;

  static Gatekeeper get _gatekeeper =>
      AtSecondaryServerImpl.getInstance().gatekeeper;

  Future<List<AtNotification>> getUndelivered() async {
    return await getFilteredSorted(
      retain: (n) {
        // Retain where
        //   Not expired &&
        //   NotificationType == sent &&
        //   NotificationStatus == queued
        // SORT them by the time they were created
        return !n.isExpired() &&
            n.type == NotificationType.sent &&
            n.notificationStatus == NotificationStatus.queued;
      },
      comparator: compareDateTime,
    );
  }

  Future<(int, int)> removeExpired() async {
    logger.info('removeExpired: maxTtl is ${AtNotification.maxTtl}'
        ' defaultTtl is ${AtNotification.defaultTtl}');
    int removed = _sweepEphemeral();
    int failed = 0;
    await for (final k in await notifStore.getExpiredKeys()) {
      try {
        await remove(k);
        removed++;
      } catch (e) {
        logger.severe('removeExpired: Failed to remove $k');
        failed++;
      }
    }
    return (removed, failed);
  }

  Future<void> reEnqueueUndelivered() async {
    for (final n in await getUndelivered()) {
      try {
        enqueue(n);
      } catch (e) {
        logger.severe('Unable to enqueue notification: $e');
        logger.severe('Notification details: ${n.toJson().toString()}');
        logger.severe('Setting status to errored');
        try {
          n.notificationStatus = NotificationStatus.errored;
          await notifStore.put(n.id!, n);
        } catch (e) {
          logger.severe('*** Error while updating stored notification: $e');
        }
      }
    }
  }

  @visibleForTesting
  PerAtSignNotifSender getPerAtSignNotifSender(Atsign atSign) {
    if (!senders.containsKey(atSign)) {
      senders[atSign] = PerAtSignNotifSender(atSign, this);
    }
    return senders[atSign]!;
  }

  /// Whether [n] is held only in memory.
  bool isEphemeral(AtNotification n) => _ephemeral.containsKey(n.id);

  /// Whether [n]'s expiry was set by the client.
  bool hasExplicitExpiry(AtNotification n) => _explicitExpiry.contains(n.id);

  /// Drops expired ephemeral notifications and returns how many it dropped.
  int _sweepEphemeral() {
    final expired = [
      for (final n in _ephemeral.values)
        if (n.isExpired()) n.id!
    ];
    for (final id in expired) {
      _ephemeral.remove(id);
      _explicitExpiry.remove(id);
    }
    return expired.length;
  }

  Future<dynamic> put(key, value) async {
    if (value is AtNotification &&
        value.notificationStatus != NotificationStatus.queued) {
      _explicitExpiry.remove(key);
    }
    if (_ephemeral.containsKey(key)) {
      _ephemeral[key] = value;
      return null;
    }
    return _notifStore.put(key, value);
  }

  /// Records [n]'s status if the atServer still holds it, in memory or in the
  /// store, and otherwise does nothing.
  Future<void> updateStatus(AtNotification n) async {
    // NOTE an ephemeral one is found and written with no await between, so
    // no removal can come in between and send the write to the store.
    if (_ephemeral.containsKey(n.id) || await _notifStore.exists(n.id!)) {
      await put(n.id, n);
    }
  }

  Future<void> remove(String notificationId) {
    _ephemeral.remove(notificationId);
    _explicitExpiry.remove(notificationId);
    return _notifStore.remove(notificationId);
  }

  Future<bool> isKeyExists(String key) async {
    return _ephemeral.containsKey(key) || await _notifStore.exists(key);
  }

  Future<AtNotification?> get(key) async {
    return _ephemeral[key] ?? await _notifStore.get(key);
  }

  Future<List<String>> getKeys({String? regex}) async {
    final pattern = RegExp(regex == null || regex.isEmpty ? '.*' : regex);
    return [
      ...await _notifStore.getKeys(regex: regex).then((s) => s.toList()),
      ..._ephemeral.keys.where(pattern.hasMatch),
    ];
  }

  int compareDateTime(AtNotification n1, AtNotification n2) {
    if (n1.notificationDateTime == null && n2.notificationDateTime == null) {
      return 0;
    }
    if (n1.notificationDateTime == null) {
      return -1;
    }
    if (n2.notificationDateTime == null) {
      return 1;
    }

    return n1.notificationDateTime!.compareTo(n2.notificationDateTime!);
  }

  /// Return a list of unexpired notifications
  /// - where [retain] returns true
  /// - sorted by the [comparator] if provided.
  ///
  /// Note the [compareDateTime] comparator which is provided in this class
  /// for convenience.
  Future<List<AtNotification>> getFilteredSorted({
    required bool Function(AtNotification) retain,
    required int Function(AtNotification, AtNotification)? comparator,
  }) async {
    List<AtNotification> values = [];

    // Iterate through all the keys
    await for (final k in await _notifStore.getKeys()) {
      //   Fetch each one in turn
      AtNotification? n = await _notifStore.get(k);
      //   Filter null (who knows)
      if (n == null) {
        continue;
      }

      if (retain(n)) {
        //   Add to list
        values.add(n);
      }
    }
    values.addAll(_ephemeral.values.where(retain));

    if (comparator != null) {
      // Sort the list using the provided comparator, if provided
      values.sort(comparator);
    }

    return values;
  }

  int defaultTtlnMillis = 15 * 60 * 1000; // 15 mins
  /// The body of the notify command that delivers [atNotification] to an
  /// atServer taking [peerFeatures]. `eph` and `eAtn` are sent only to one
  /// that takes them, so the default, none, is what every atServer takes.
  @visibleForTesting
  String prepareNotifyCommandBody(AtNotification atNotification,
      {Set<String> peerFeatures = const {}}) {
    // [gkc] I really don't like that the command string is being built from
    // the end backwards to the start; it has confused me every time I've
    // looked at this code.
    String commandBody;
    commandBody = '${atNotification.notification}';
    if (atNotification.atValue != null) {
      commandBody = '$commandBody:${atNotification.atValue}';
    }
    var atMetaData = atNotification.atMetadata;
    if (atMetaData != null) {
      // One emission block for every notification that carries metadata —
      // client-issued delete notifications carry it too (isEncrypted at
      // minimum, ttr:ccd etc. when supplied) and their wire shape must not
      // change. The AUTO-delete stays metadata-free unless the client
      // asserted :dAt (DeleteVerbHandler._notify attaches metadata only
      // then), so an ordinary delete's wire shape is exactly what it
      // always was.
      //
      // appMetadata is the LAST element of the grammar's `metadata`;
      // since this body is built back-to-front, it is prepended first.
      if (atNotification.atMetadata!.appMetadata != null) {
        commandBody =
            '${AtConstants.appMetadata}:${Metadata.encodeAppMetadata(atNotification.atMetadata!.appMetadata!)}:$commandBody';
      }
      if (atNotification.atMetadata!.immutable == true) {
        commandBody = '${AtConstants.immutable}:true:$commandBody';
      }
      if (atNotification.atMetadata!.skeEncAlgo != null) {
        commandBody =
            '${AtConstants.sharedKeyEncryptedEncryptingAlgo}:${atNotification.atMetadata!.skeEncAlgo}:$commandBody';
      }
      if (atNotification.atMetadata!.skeEncKeyName != null) {
        commandBody =
            '${AtConstants.sharedKeyEncryptedEncryptingKeyName}:${atNotification.atMetadata!.skeEncKeyName}:$commandBody';
      }
      if (atNotification.atMetadata!.ivNonce != null) {
        commandBody =
            '${AtConstants.ivOrNonce}:${atNotification.atMetadata!.ivNonce}:$commandBody';
      }
      if (atNotification.atMetadata!.encAlgo != null) {
        commandBody =
            '${AtConstants.encryptingAlgo}:${atNotification.atMetadata!.encAlgo}:$commandBody';
      }
      if (atNotification.atMetadata!.encKeyName != null) {
        commandBody =
            '${AtConstants.encryptingKeyName}:${atNotification.atMetadata!.encKeyName}:$commandBody';
      }
      if (atNotification.atMetadata!.pubKeyHash != null) {
        commandBody =
            '${AtConstants.sharedWithPublicKeyHash}:${atNotification.atMetadata!.pubKeyHash?.hash}:${AtConstants.sharedWithPublicKeyHashingAlgo}:${atNotification.atMetadata!.pubKeyHash?.hashingAlgo}:$commandBody';
      }
      if (atNotification.atMetadata!.pubKeyCS != null) {
        commandBody =
            '${AtConstants.sharedWithPublicKeyCheckSum}:${atNotification.atMetadata!.pubKeyCS}:$commandBody';
      }
      if (atNotification.atMetadata!.sharedKeyEnc != null) {
        commandBody =
            '${AtConstants.sharedKeyEncrypted}:${atNotification.atMetadata!.sharedKeyEnc}:$commandBody';
      }

      String? isEncryptedStr =
          (atNotification.atMetadata!.isEncrypted ?? false) ? 'true' : 'false';
      commandBody = '${AtConstants.isEncrypted}:$isEncryptedStr:$commandBody';

      // The four timestamps sit between ccd and dataSignature in the
      // grammar's `metadata`, so in this back-to-front build they
      // are prepended (in reverse order) between the isEncrypted prepend
      // above and the ttr:ccd prepend below.
      if (atMetaData.availableAt != null) {
        commandBody = 'aAt:'
            '${VerbUtil.formatIso8601Micros(atMetaData.availableAt!)}'
            ':$commandBody';
      }
      if (atMetaData.expiresAt != null) {
        commandBody = 'eAt:'
            '${VerbUtil.formatIso8601Micros(atMetaData.expiresAt!)}'
            ':$commandBody';
      }
      if (atMetaData.updatedAt != null) {
        commandBody = 'uAt:'
            '${VerbUtil.formatIso8601Micros(atMetaData.updatedAt!)}'
            ':$commandBody';
      }
      if (atMetaData.createdAt != null) {
        commandBody = 'cAt:'
            '${VerbUtil.formatIso8601Micros(atMetaData.createdAt!)}'
            ':$commandBody';
      }

      if (atMetaData.ttr != null) {
        commandBody =
            'ttr:${atMetaData.ttr}:ccd:${atMetaData.isCascade}:$commandBody';
      }
      if (atMetaData.ttb != null) {
        commandBody = 'ttb:${atMetaData.ttb}:$commandBody';
      }
      if (atMetaData.ttl != null) {
        commandBody = 'ttl:${atMetaData.ttl}:$commandBody';
      }
    }
    if (isEphemeral(atNotification) &&
        peerFeatures.contains(InfoFeature.notifyEph)) {
      commandBody = 'eph:$commandBody';
    }
    if (hasExplicitExpiry(atNotification) &&
        peerFeatures.contains(InfoFeature.notifyEAtn)) {
      commandBody = 'eAtn:'
          '${VerbUtil.formatIso8601Micros(atNotification.expiresAt!)}'
          ':$commandBody';
    } else if (atNotification.ttl == null) {
      logger.warning('ttln on ${atNotification.id} is null');
      commandBody = 'ttln:$defaultTtlnMillis:$commandBody';
    } else {
      // ttln is not null
      if (atNotification.expiresAt == null) {
        // should never happen
        logger.warning('expiresAt on ${atNotification.id} is null');
        commandBody = 'ttln:$defaultTtlnMillis:$commandBody';
      } else {
        // expiresAt has a valid value
        // set ttln in the issued command based on the difference between
        // now and expiresAt, so we approximately preserve expiresAt on the
        // receiving side
        //       expiresAt = DateTime.now()
        //           .toUtcMillisecondsPrecision()
        //           .add(Duration(milliseconds: ttl!));
        int ttln = atNotification.expiresAt!.millisecondsSinceEpoch -
            DateTime.now().millisecondsSinceEpoch;
        // If we've somehow already passed the expiresAt, then set it 1 ms
        if (ttln <= 0) {
          ttln = 1;
        }
        commandBody = 'ttln:$ttln:$commandBody';
      }
    }

    commandBody = 'notifier:${atNotification.notifier}:$commandBody';
    commandBody =
        'messageType:${atNotification.messageType.toString().split('.').last}:$commandBody';
    if (atNotification.opType != null) {
      commandBody =
          '${atNotification.opType.toString().split('.').last}:$commandBody';
    }
    // prepending id to the notify command.
    commandBody = 'id:${atNotification.id!}:$commandBody';
    return commandBody;
  }

  /// A report on [n]'s live pushes, sent once the feeds have settled them
  /// or [livePushTimeout] has passed; null while telemetry is off.
  LivePushReport? _startReport(AtNotification n) {
    if (!telemetry.isEnabled) {
      return null;
    }
    late final LivePushReport report;
    report = _zone.run(() => LivePushReport((List<LivePush> written) {
          _pendingReports.remove(report);
          telemetry.received(n, pushedTo: written);
        }, timeout: livePushTimeout, about: 'notification ${n.id}'));
    _pendingReports.add(report);
    return report;
  }
}

class PerAtSignNotifSender {
  @visibleForTesting
  static Duration initialDelay = const Duration(milliseconds: 200);
  @visibleForTesting
  static Duration maxDelay = const Duration(seconds: 10);
  static final phi = 1.618034;

  final Atsign atSign;
  final NotificationManager notifMgr;
  final StreamController<AtNotification> notifs = StreamController();
  late final AtSignLogger logger;
  late final StreamSubscription<AtNotification> sub;

  PerAtSignNotifSender(this.atSign, this.notifMgr) {
    logger = AtSignLogger(' PerAtSignNotifSender ($atSign) ');
    sub = notifs.stream.listen(onNotif, onDone: () => logger.info('Done'));
    logger.info('Listening');
  }

  Future<void> onNotif(AtNotification n) async {
    sub.pause(); // we want to handle one at a time

    try {
      await send(n);
    } catch (e, st) {
      logger.severe('send(notif) threw unexpected exception $e\n$st');
    } finally {
      sub.resume();
    }
  }

  @visibleForTesting
  Future<void> send(AtNotification n) async {
    if (logger.isLoggable('info')) {
      logger.info('send: ${n.id} (${n.notification})');
    }

    if (n.toAtSign?.toAtsign() != atSign) {
      logger.severe('toAtsign is ${n.toAtSign} but we are for $atSign');
      return;
    }

    if (n.notificationStatus != NotificationStatus.queued) {
      logger.severe('need status queued but got ${n.notificationStatus}');
      return;
    }

    final int keyLength = notificationKeyLength(n.notification ?? '',
        cached: notificationCachedByRecipient(n));
    if (keyLength > maxNotificationKeyLength) {
      logger.severe('Not sending notification ${n.id}: its key would be'
          ' $keyLength characters long where $atSign holds it, over the'
          ' limit of $maxNotificationKeyLength');
      n.notificationStatus = NotificationStatus.errored;
      notifMgr.telemetry.settled(n);
      try {
        await notifMgr.updateStatus(n);
      } catch (e) {
        logger.warning('Exception $e while setting status errored on ${n.id}');
      }
      return;
    }

    Duration delay = initialDelay;
    bool warned = false;
    while (true) {
      // Delivery is retried until it succeeds, either atSign's gate refuses
      // it, the notification expires or the atSign is not in the directory,
      // so a closed manager must break the loop explicitly:
      // otherwise every undelivered notification keeps retrying past
      // server shutdown, against a keystore that `stop()` closes right
      // after us.
      if (notifMgr.closed) {
        logger.info('NotificationManager is closed - abandoning ${n.id}');
        return;
      }
      try {
        // not much point in sending expired notifications, is there
        if (n.isExpired()) {
          logger.warning('Notification ${n.id}'
              ' (${sanitiseForLogging(n.notification ?? '')}) to $atSign has'
              ' expired undelivered - giving up on it');
          n.notificationStatus = NotificationStatus.expired;
          notifMgr.telemetry.settled(n);
          try {
            await notifMgr.updateStatus(n);
          } catch (e) {
            logger.warning(
                'Exception $e while setting status expired on ${n.id}');
          }
          return;
        }

        // The gate may have changed since the notification was queued.
        if (!_gateReachesRecipientOf(n)) {
          return await _endAsNotReached(n);
        }

        //   get outbound client and send notify command
        var outBoundClient =
            await notifMgr.notifyConnectionsPool.getOutboundClient(atSign);
        final peerFeatures = {
          if (notifMgr.isEphemeral(n) &&
              await outBoundClient.usePeerFeature(InfoFeature.notifyEph))
            InfoFeature.notifyEph,
          if (notifMgr.hasExplicitExpiry(n) &&
              await outBoundClient.usePeerFeature(InfoFeature.notifyEAtn))
            InfoFeature.notifyEAtn,
        };
        var notifyCommandBody =
            notifMgr.prepareNotifyCommandBody(n, peerFeatures: peerFeatures);
        // NOTE asked again, with nothing awaited before the send: the gate may
        // have changed while the recipient's atServer was being connected to.
        if (!_gateReachesRecipientOf(n)) {
          return await _endAsNotReached(n);
        }
        var notifyResponse = await outBoundClient.notify(notifyCommandBody);
        // if response was data:success - great, we're done!
        if (notifyResponse == 'data:success') {
          n.notificationStatus = NotificationStatus.delivered;
          notifMgr.telemetry.settled(n);
          if (logger.isLoggable('info')) {
            logger.info('Delivered ${n.id} (${n.notification})');
          }
          try {
            await notifMgr.updateStatus(n);
          } catch (e) {
            logger.warning(
                'Exception $e while setting status delivered on ${n.id}');
          }
          return;
        } else {
          throw Exception('Unexpected response $notifyResponse');
        }
      } catch (e) {
        if (e is NotAcceptedException ||
            e is QuarantineLimitException ||
            e is QuarantineSizeException) {
          logger.warning('$atSign refused notification ${n.id}'
              ' (${sanitiseForLogging(n.notification ?? '')}) - giving up on'
              ' it: ${sanitiseForLogging('$e')}');
          n.notificationStatus = NotificationStatus.refused;
          notifMgr.telemetry.settled(n);
          try {
            await notifMgr.updateStatus(n);
          } catch (e) {
            logger.warning(
                'Exception $e while setting status refused on ${n.id}');
          }
          return;
        }
        String cause = '$e';
        try {
          await notifMgr.notifyConnectionsPool.secondaryAddressFinder
              .findSecondary(atSign);
        } on SecondaryNotFoundException catch (_) {
          logger.warning('no such atSign $atSign - giving up on ${n.id}');
          n.notificationStatus = NotificationStatus.errored;
          notifMgr.telemetry.settled(n);
          try {
            await notifMgr.updateStatus(n);
          } catch (e) {
            logger.warning(
                'Exception $e while setting status errored on ${n.id}');
          }
          return;
        } catch (e) {
          cause = '$cause; asking the atDirectory failed: $e';
        }
        final String failure = 'Sending notification ${n.id} to $atSign failed,'
            ' next attempt in $delay: ${sanitiseForLogging(cause)}';
        // NOTE one warning for each notification, however often it is retried.
        if (warned) {
          logger.info(failure);
        } else {
          logger.warning(failure);
          warned = true;
        }
        await Future.delayed(delay);
        if (delay < maxDelay) {
          delay = Duration(
              milliseconds: min((delay.inMilliseconds * phi).floor(),
                  maxDelay.inMilliseconds));
        }
      }
    }
  }

  /// Whether this atSign's gate lets [n] go to its recipient now.
  bool _gateReachesRecipientOf(AtNotification n) =>
      NotificationManager._gatekeeper.admits(n.notification ?? '', atSign);

  /// Ends [n] as refused, by this atSign's own gate.
  Future<void> _endAsNotReached(AtNotification n) async {
    logger.warning('Not sending notification ${n.id}'
        ' (${sanitiseForLogging(n.notification ?? '')}) to $atSign:'
        " this atSign's gate no longer reaches it there");
    n.notificationStatus = NotificationStatus.refused;
    notifMgr.telemetry.settled(n);
    try {
      await notifMgr.updateStatus(n);
    } catch (e) {
      logger.warning('Exception $e while setting status refused on ${n.id}');
    }
  }

  Future<void> close() async {
    await sub.cancel();
    await notifs.close();
  }
}
