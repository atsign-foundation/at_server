import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/connection/inbound/inbound_write_queue.dart';
import 'package:at_secondary/src/enroll/enroll_datastore_value.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/notification/monitor_sink.dart';
import 'package:at_secondary/src/notification/notification_manager_impl.dart';
import 'package:at_secondary/src/utils/logging_util.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';

/// Handles `monitor`: gives the connection one feed of live notifications,
/// replacing any feed it had, after writing the stored ones an epoch asks
/// for.
class MonitorVerbHandler extends AbstractVerbHandler {
  static Monitor monitor = Monitor();

  MonitorVerbHandler(super.keyStore, this.notifMgr);

  NotificationManager notifMgr;

  @override
  CommandVerb get commandVerb => CommandVerb.monitor;

  @override
  Verb getVerb() {
    return monitor;
  }

  /// Runs `monitor`. When its replay fails, refuses it with that error and
  /// then closes the connection.
  @override
  Future<void> process(String command, InboundConnection atConnection) async {
    try {
      await super.process(command, atConnection);
    } on _ReplayFailed catch (failed) {
      await GlobalExceptionHandler.getInstance().handleThrown(failed.error,
          stackTrace: failed.stackTrace, atConnection: atConnection);
      await atConnection.close();
    }
  }

  @override
  Future<void> processVerb(
      Response response,
      HashMap<String, String?> verbParams,
      InboundConnection atConnection) async {
    if (!atConnection.metaData.isAuthenticated) {
      throw UnAuthenticatedException(
          'Failed to execute verb. monitor requires authentication');
    }
    final AtConnectionMetaData metaData = atConnection.metaData;
    if (metaData is InboundConnectionMetadata &&
        metaData.enrollmentId == null) {
      throw UnAuthorizedException(
          'monitor requires a connection that carries an enrollment id');
    }
    // If regex is not provided by user, set regex to ".*" to match all the possibilities
    // else set regex to the value given by the user.
    final RegExp regex;
    try {
      regex = RegExp(verbParams[AtConstants.regex] ?? '.*');
    } catch (e) {
      throw InvalidSyntaxException(
          'Invalid regex: ${verbParams[AtConstants.regex]}');
    }
    final String? epoch = verbParams[AtConstants.epochMilliseconds];
    final int? sinceMillis = epoch == null ? null : int.parse(epoch);

    final EnrollDataStoreValue? enrollment =
        metaData is InboundConnectionMetadata
            ? await resolveEnrollment(metaData.enrollmentId!)
            : null;
    final _MonitorFeed feed = _MonitorFeed(
        this, atConnection, regex, enrollment,
        withSelf: verbParams[AtConstants.monitorSelfNotifications] ==
            AtConstants.monitorSelfNotifications);
    final MonitorSink? previous = notifMgr.addMonitor(feed);
    feed._replaced = previous;
    if (previous == null && metaData is InboundConnectionMetadata) {
      unawaited(
          metaData.closed.then((_) => notifMgr.removeMonitor(atConnection)));
    }
    try {
      final List<AtNotification> backlog = sinceMillis == null
          ? const <AtNotification>[]
          : await notifMgr.getFilteredSorted(
              retain: (AtNotification n) => feed.replays(n, sinceMillis),
              comparator: notifMgr.compareDateTime);
      await feed.open(backlog);
    } catch (e, st) {
      // NOTE ended here, not only by the close in process(): a batch runs
      // monitor through processInternal, which leaves the connection open.
      notifMgr.removeMonitor(atConnection, only: feed);
      throw _ReplayFailed(e, st);
    }
    atConnection.isMonitor = true;
  }
}

/// A connection's feed of live notifications, written one at a time in the
/// order they were queued, each authorized for the enrollment the
/// connection stands on when it is written.
///
/// While the replay runs, a live push is held only when the feed's regex
/// matches it and the connection's enrollment may read it, and is counted
/// against the connection's unsent-bytes limit as the UTF-8 length of the
/// exact line it would write.
class _MonitorFeed implements MonitorSink {
  _MonitorFeed(this._handler, this.connection, this._regex, this._enrollment,
      {required bool withSelf})
      : _withSelf = withSelf;

  final MonitorVerbHandler _handler;
  final RegExp _regex;
  final bool _withSelf;

  /// The connection's enrollment as read when `monitor` ran, which decides
  /// only what a replay holds.
  final EnrollDataStoreValue? _enrollment;

  /// The zone of the monitor connection the feed was created on, where it
  /// drains, whichever connection queued the notification.
  final Zone _zone = Zone.current;

  /// Completes when the replay is done, releasing the live pushes.
  final Completer<void> _opened = Completer<void>();

  /// The sender and id of each notification the replay wrote, consulted only
  /// by pushes queued during the replay.
  final Set<(String?, String?)> _replayed = <(String?, String?)>{};

  /// The feed this one replaced, until its pushes have settled; closed with
  /// this one.
  MonitorSink? _replaced;

  final Queue<_Queued> _queued = Queue<_Queued>();
  int _queuedDuringReplay = 0;
  bool _draining = false;
  Completer<void>? _idle;
  int _droppedOnClose = 0;
  bool _closed = false;

  @override
  final InboundConnection connection;

  @override
  int get queued => _queued.length;

  @override
  Future<void> get idle {
    if (_isIdle) {
      return Future<void>.value();
    }
    return (_idle ??= Completer<void>()).future;
  }

  @override
  void push(AtNotification n, {LivePushReport? report}) {
    if (!_takesType(n)) {
      return;
    }
    final bool duringReplay = !_opened.isCompleted;
    String? line;
    int held = 0;
    if (duringReplay) {
      if (!_takes(n)) {
        return;
      }
      // NOTE before hold, so a push the enrollment may not read does not count
      // toward the connection's limit.
      if (!_mayRead(n)) {
        _dropped(n, _notAuthorizedReason);
        return;
      }
      line = _line(n);
      if (connection case final DrainableConnection drainable) {
        held = utf8Length(line);
        if (!drainable.hold(held)) {
          _dropped(n, _invalidReason);
          return;
        }
      }
      _queuedDuringReplay++;
    }
    _queued.add((
      n: n,
      duringReplay: duringReplay,
      report: report,
      slot: report?.expect() ?? -1,
      line: line,
      held: held,
    ));
    _drainSoon();
  }

  /// Whether `monitor:<sinceMillis>` replays [n] to this feed. Replay
  /// matches the key alone; live delivery also matches the sender.
  bool replays(AtNotification n, int sinceMillis) =>
      !n.isExpired() &&
      (n.notificationDateTime?.millisecondsSinceEpoch ?? 0) > sinceMillis &&
      _takesType(n) &&
      (n.notification?.contains(_regex) ?? false);

  /// Writes [backlog] once the feed this one replaced has settled, then
  /// releases the live pushes queued behind it. Each stored notification
  /// waits until the connection has nothing waiting to be sent.
  Future<void> open(List<AtNotification> backlog) async {
    final InboundConnection connection = this.connection;
    try {
      await _replaced?.idle;
      _replaced = null;
      for (final AtNotification n in backlog) {
        if (connection case final DrainableConnection drainable) {
          await drainable.drained;
        }
        if (_closed || connection.isInValid()) {
          break;
        }
        if (await _write(n) != null) {
          _replayed.add((n.fromAtSign, n.id));
        }
      }
    } finally {
      _release();
    }
  }

  @override
  void close() {
    _replaced?.close();
    _replaced = null;
    if (_closed) {
      return;
    }
    _closed = true;
    _release();
  }

  /// Releases the live pushes queued behind the replay, once.
  void _release() {
    if (_opened.isCompleted) {
      return;
    }
    _opened.complete();
    if (_queuedDuringReplay == 0) {
      _replayed.clear();
    }
    _drainSoon();
    _settleIdle();
  }

  bool get _isIdle => _opened.isCompleted && !_draining && _queued.isEmpty;

  void _settleIdle() {
    if (!_isIdle) {
      return;
    }
    final Completer<void>? idle = _idle;
    _idle = null;
    idle?.complete();
  }

  // NOTE drained from a microtask in the feed's own zone, so outside a replay
  // the regex runs in this feed's own turn, and nothing the drain does lands
  // on the connection that queued the notification.
  void _drainSoon() {
    if (_draining || !_opened.isCompleted || _queued.isEmpty) {
      return;
    }
    _draining = true;
    _zone.scheduleMicrotask(() => unawaited(_drain()));
  }

  /// Settles the queued notifications one at a time, in order. A failure
  /// delivering one is logged at severe, and the drain goes on to the next.
  Future<void> _drain() async {
    try {
      while (_queued.isNotEmpty) {
        final _Queued q = _queued.removeFirst();
        LivePush? written;
        try {
          if (connection case final DrainableConnection drainable
              when q.held > 0) {
            drainable.release(q.held);
          }
          if (_wanted(q)) {
            written = await _write(q.n, line: q.line);
          }
        } catch (e, st) {
          _handler.logger.severe('Unexpected exception $e while pushing'
              ' notification ${q.n.id} to ${_describeConnection()}\n$st');
        }
        if (q.duringReplay && --_queuedDuringReplay == 0) {
          _replayed.clear();
        }
        q.report?.settle(q.slot, written);
      }
    } finally {
      _draining = false;
      if (_closed && _droppedOnClose > 0) {
        _handler.logger.warning('Dropped $_droppedOnClose queued'
            ' notification${_droppedOnClose == 1 ? '' : 's'} for'
            ' ${_describeConnection()}: its monitor feed has ended');
        _droppedOnClose = 0;
      }
      _settleIdle();
    }
  }

  /// Whether [q] is one this feed writes, counting it as dropped instead
  /// once the feed has ended.
  bool _wanted(_Queued q) {
    if (!_takes(q.n) || _replayed.contains((q.n.fromAtSign, q.n.id))) {
      return false;
    }
    if (_closed) {
      _droppedOnClose++;
      return false;
    }
    return true;
  }

  bool _takesType(AtNotification n) =>
      n.type == NotificationType.received ||
      (_withSelf && n.type == NotificationType.self);

  bool _takes(AtNotification n) =>
      _takesType(n) &&
      ((n.notification?.contains(_regex) ?? false) ||
          (n.fromAtSign?.replaceAll('@', '').contains(_regex) ?? false));

  /// Whether [_enrollment] may read [n], as [_write] asks of the stored one.
  bool _mayRead(AtNotification n) {
    final InboundConnectionMetadata metaData =
        connection.metaData as InboundConnectionMetadata;
    return _handler.isAuthorizedSync(_enrollment, metaData.enrollmentId,
        cram: AbstractVerbHandler.isCramConnection(metaData),
        atKey: n.notification);
  }

  /// Writes [n], as [line] when given, if the connection may have it,
  /// returning the push, or null after logging why it was not written. Closes
  /// the connection when its enrollment is no longer approved.
  Future<LivePush?> _write(AtNotification n, {String? line}) async {
    final InboundConnectionMetadata metaData =
        connection.metaData as InboundConnectionMetadata;
    if (_closed || connection.isInValid()) {
      _dropped(n, _invalidReason);
      return null;
    }
    if (n.isExpired()) {
      _dropped(n, 'it has expired');
      return null;
    }
    LivePush push;
    do {
      if (!metaData.isAuthenticated) {
        _dropped(n, 'the connection is not authenticated');
        return null;
      }
      // NOTE read in the same step as isAuthorized reads them, so the push is
      // reported as the enrollment that authorized it.
      push = (enrollmentId: metaData.enrollmentId, authType: metaData.authType);
      final bool ended;
      final bool authorized;
      try {
        ended = await AbstractVerbHandler.closeIfEnrollmentEnded(connection);
        authorized = !ended &&
            await _handler.isAuthorized(metaData, atKey: n.notification);
      } catch (e) {
        _handler.logger.severe('$e while looking up the enrollment for'
            ' notification ${n.id}'
            ' (${sanitiseForLogging(n.notification ?? '')}) to'
            ' ${_describeConnection()}');
        return null;
      }
      if (ended) {
        _dropped(n, 'its enrollment is no longer approved');
        return null;
      }
      if (!authorized) {
        _dropped(n, _notAuthorizedReason);
        return null;
      }
      if (_closed || connection.isInValid()) {
        _dropped(n, _invalidReason);
        return null;
      }
      // NOTE authorized again whenever the connection re-authenticated
      // during the lookup: a push is written only for the enrollment the
      // connection stands on when it is written.
    } while (!metaData.isAuthenticated ||
        metaData.enrollmentId != push.enrollmentId ||
        metaData.authType != push.authType);
    try {
      await connection.write(line ?? _line(n));
      return push;
    } catch (e) {
      _handler.logger.severe('$e while delivering notification ${n.id}'
          ' (${sanitiseForLogging(n.notification ?? '')}) to'
          ' ${_describeConnection()}');
      return null;
    }
  }

  String _line(AtNotification n) =>
      'notification: ${jsonEncode(n.mapForClient)}\n';

  static const String _notAuthorizedReason = 'not authorized for that key';

  String get _invalidReason => _closed || connection.metaData.isClosed
      ? 'the connection is closed'
      : 'the connection is idle or stale';

  void _dropped(AtNotification n, String why) {
    // NOTE at warning: a dropped push is otherwise indistinguishable from one
    // that was never sent.
    _handler.logger.warning('Not delivering notification ${n.id}'
        ' (${sanitiseForLogging(n.notification ?? '')}) to'
        ' ${_describeConnection()}: $why');
  }

  String _describeConnection() {
    final AtConnectionMetaData metaData = connection.metaData;
    return metaData is InboundConnectionMetadata
        ? describeInboundConnection(metaData)
        : 'session ${metaData.sessionID}';
  }
}

/// A `monitor` whose replay failed with [error].
final class _ReplayFailed implements Exception {
  _ReplayFailed(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}

/// A notification queued on a feed, with the report slot it settles, and the
/// line and byte count held for it during a replay.
typedef _Queued = ({
  AtNotification n,
  bool duringReplay,
  LivePushReport? report,
  int slot,
  String? line,
  int held,
});

extension MapForClient on AtNotification {
  Map<String, dynamic> get mapForClient => {
        AtConstants.id: id,
        AtConstants.from: fromAtSign,
        AtConstants.to: toAtSign,
        AtConstants.key: notification,
        AtConstants.value: atValue,
        AtConstants.operation: opType?.name,
        AtConstants.epochMilliseconds:
            notificationDateTime!.millisecondsSinceEpoch,
        AtConstants.messageType: messageType?.toString(),
        AtConstants.isEncrypted: atMetadata?.isEncrypted ?? false,
        "metadata": {
          "ttr": atMetadata?.ttr,
          "ttl": atMetadata?.ttl,
          "ttb": atMetadata?.ttb,
          "sharedKeyEnc": atMetadata?.sharedKeyEnc,
          "pubKeyCS": atMetadata?.pubKeyCS,
          "dataSignature": atMetadata?.dataSignature,
          "encKeyName": atMetadata?.encKeyName,
          "encAlgo": atMetadata?.encAlgo,
          "ivNonce": atMetadata?.ivNonce,
          "skeEncKeyName": atMetadata?.skeEncKeyName,
          "skeEncAlgo": atMetadata?.skeEncAlgo,
          "availableAt": atMetadata?.availableAt.toString(),
          "expiresAt": (atMetadata?.expiresAt ?? expiresAt).toString(),
          "pubKeyHash": atMetadata?.pubKeyHash != null
              ? jsonEncode(atMetadata?.pubKeyHash?.toJson())
              : null,
          // The client parses this with Metadata.decodeAppMetadata,
          // which accepts a Map (emitted here) or a base64 string.
          AtConstants.appMetadata: atMetadata?.appMetadata?.toJson(),
        }
      };
}
