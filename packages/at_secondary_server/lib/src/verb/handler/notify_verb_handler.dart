import 'dart:async';
import 'dart:collection';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/caching/cache_manager.dart';
import 'package:at_secondary/src/connection/inbound/connection_util.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/constants/wire_param_names.dart';
import 'package:at_secondary/src/notification/notification_key_length.dart';
import 'package:at_secondary/src/notification/notification_manager_impl.dart';
import 'package:at_secondary/src/notification/reserved_namespace.dart';
import 'package:at_secondary/src/server/at_secondary_config.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/utils/logging_util.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';
import 'package:at_utils/at_utils.dart';
import 'package:meta/meta.dart';
import 'package:mutex/mutex.dart';

enum Type { sent, received }

class NotifyVerbHandler extends AbstractVerbHandler {
  static Notify notify = Notify();

  /// Why a client's `messageType:text` notification is refused.
  static const textNotSupported = 'messageType:text is no longer supported';

  /// Why a `notify:all` is refused.
  static const allNotSupported =
      'notify:all is no longer supported: send notify: to each recipient';

  /// The longest notification id a notify may carry.
  static const int maxIdLength = 36;

  /// Why a notify whose id is longer than [maxIdLength] is refused.
  static const idTooLong =
      'notification id must have at most $maxIdLength characters';

  static final RegExp _overlongId =
      RegExp('^notify:id:[a-z0-9_-]{${maxIdLength + 1}}', caseSensitive: false);

  final NotificationManager notifMgr;

  NotifyVerbHandler(super.keyStore, this.notifMgr);

  AtNotificationBuilder atNotificationBuilder = AtNotificationBuilder();

  Mutex processNotificationMutex = Mutex();

  @override
  CommandVerb get commandVerb => CommandVerb.notify;

  @override
  Verb getVerb() {
    return notify;
  }

  /// Whether [command] is a `notify:all`, which is refused.
  static bool isNotifyAll(String command) =>
      command == 'notify:all' || command.startsWith('notify:all:');

  /// The fields of [command], or none for an id longer than [maxIdLength],
  /// which [processVerb] refuses once it knows the connection has
  /// authenticated. Throws [InvalidSyntaxException] for a `notify:all`,
  /// however it is formed.
  @override
  HashMap<String, String?> parse(String command) {
    if (isNotifyAll(command)) {
      throw InvalidSyntaxException(allNotSupported);
    }
    return _overlongId.hasMatch(command) ? HashMap() : super.parse(command);
  }

  /// Throws an [SecondaryNotFoundException] if unable to establish connection to another secondary
  /// Throws an [UnAuthorizedException] if notify if invoked with handshake=true and without a successful handshake
  ///  Throws an [notifyException] if there is exception during notify operation
  @override
  Future<void> processVerb(
      Response response,
      HashMap<String, String?> verbParams,
      InboundConnection atConnection) async {
    try {
      await processNotificationMutex.acquire();
      atNotificationBuilder.reset();
      var atConnectionMetadata =
          atConnection.metaData as InboundConnectionMetadata;
      _validateNotifyVerbParams(verbParams);
      refuseConflictingLifetime(verbParams);
      var currentAtSign = AtSecondaryServerImpl.getInstance().currentAtSign;
      if (verbParams[AtConstants.forAtSign] != null) {
        verbParams[AtConstants.forAtSign] =
            verbParams[AtConstants.forAtSign]!.toAtsign();
      }
      if (verbParams[AtConstants.atSign] != null) {
        verbParams[AtConstants.atSign] =
            verbParams[AtConstants.atSign]!.toAtsign();
      }
      if (!hasLoggedIn(atConnectionMetadata)) {
        throw UnAuthenticatedException(
            'Notify command cannot be executed without authentication');
      }
      if (_overlongId
          .hasMatch(verbParams[paramFullCommandAsReceived] ?? '')) {
        throw InvalidSyntaxException(idTooLong);
      }
      // When connection is authenticated, it indicates the sender side of the
      // the notification
      // If the currentAtSign and forAtSign are same, store the notification and return
      // Else, store the notification to keystore and notify to the toAtSign.
      if (atConnectionMetadata.isAuthenticated) {
        await _handleAuthenticatedConnection(
            currentAtSign, verbParams, atConnectionMetadata, response);
      }
      // When connection is polAuthenticated, it indicates the receiver side of the
      // the notification. Store the notification to the keystore.
      else {
        await _handlePolAuthenticatedConnection(
            currentAtSign, verbParams, atConnectionMetadata, response);
      }
    } finally {
      processNotificationMutex.release();
    }
  }

  Future<void> _handlePolAuthenticatedConnection(
      Atsign currentAtSign,
      HashMap<String, String?> verbParams,
      InboundConnectionMetadata polConnectionMetadata,
      Response response) async {
    if (logger.isLoggable('info')) {
      logger.info('Processing notification id ${verbParams[AtConstants.id]}');
    }
    if (_isText(verbParams)) {
      logger.warning('Dropped text notification ${verbParams[AtConstants.id]}'
          ' from ${polConnectionMetadata.fromAtSign}: $textNotSupported');
      response.data = 'data:success';
      return;
    }
    _refuseForeignAtSigns(verbParams,
        currentAtSign: currentAtSign,
        fromAtSign: polConnectionMetadata.fromAtSign!);
    final String atKey = verbParams[AtConstants.atKey]!;
    if (!isWellFormedAtKey(atKey)) {
      logger.warning('Dropping notification ${verbParams[AtConstants.id]}'
          ' from ${polConnectionMetadata.fromAtSign!.toAtsign()}: its key is'
          ' not a well-formed atKey');
      response.data = 'data:success';
      return;
    }
    // NOTE another atSign's notification never lands in a reserved namespace.
    final String? reserved = reservedNamespaceOf(atKey);
    if (reserved != null) {
      logger.warning('Dropping notification ${verbParams[AtConstants.id]}'
          ' from ${polConnectionMetadata.fromAtSign!.toAtsign()}: it uses'
          ' reserved namespace ${sanitiseForLogging(reserved)}');
      response.data = 'data:success';
      return;
    }
    // NOTE ahead of the duplicate check below, whose answer would tell a
    // refused atSign whether a notification id is held here.
    AtSecondaryServerImpl.getInstance()
        .gatekeeper
        .requireAccepted(atKey, polConnectionMetadata.fromAtSign!);

    var atNotificationBuilder = _populateNotificationBuilder(verbParams,
        fromAtSign: polConnectionMetadata.fromAtSign!.toAtsign(),
        isPublic: _isPublic(atKey));

    AtNotification n = atNotificationBuilder.build();

    // If the the notification has expired, do not store it
    // Instead, log a warning, but return data:success as it is not
    // definitely an error condition
    if (n.isExpired()) {
      logger.warning('Notification ${n.id} from ${n.fromAtSign} has expired');
      response.data = 'data:success';
      return;
    }

    // If we already have a notification with this ID, do not store it
    // Instead, log a warning, but return data:success for idempotency reasons
    if (await notifMgr.isKeyExists(n.id!)) {
      logger.warning('We have already received notification ${n.id}');
      response.data = 'data:success';
      return;
    }

    // When Operation is update, cache key only when TTR is set.
    // Also, If operation is delete removed the cached key - irrespective of TTR value.
    final OperationType operationType =
        getOperationType(verbParams[AtConstants.operation]);
    final bool caches = _cachedByRecipient(verbParams);
    final String cachedNotificationKey =
        '${AtConstants.cached}:${atNotificationBuilder.notification}';
    // NOTE checked before the notification is stored, so one whose key
    // cannot be cached is refused with nothing stored or pushed.
    if (caches) {
      refuseOverlongNotificationKey(atNotificationBuilder.notification!,
          cached: true);
    }

    // Store and send the notification
    await notifMgr.notify(n,
        ephemeral: isEphemeral(verbParams), reportReceived: true);

    // Everything after here is to do with auto-caching based on notifications
    if (!caches) {
      response.data = 'data:success';
      return;
    }
    // Sender-asserted timestamps travel to the keystore explicitly, so the
    // cached key is stored with the origin's values. Passed on EVERY write
    // that transmits them — a refresh of an existing cached key included —
    // because direct keystore writes have no retain-merge to carry a
    // previously-asserted expiry forward.
    final asserted = _assertedTimestampsFromParams(verbParams);

    // If operationType is delete, remove the cached key only
    // when cascade delete is set to true
    int? cachedKeyCommitId;
    if (operationType == OperationType.delete) {
      cachedKeyCommitId = await _removeCachedKey(cachedNotificationKey,
          deletedAt: atNotificationBuilder.atMetaData?.updatedAt);
      //write the latest commit id to the StatsNotificationService
      _writeStats(cachedKeyCommitId, operationType.name);
      response.data = 'data:success';
      return;
    }

    // NOTE the keystore changes the metadata it is given, and monitor feeds may
    // not yet have serialised the notification's, so the cache write has its own.
    final AtMetaData cacheMetadata =
        _metadataFromParams(verbParams, isPublic: _isPublic(atKey));
    final AtCacheManager cacheManager =
        AtSecondaryServerImpl.getInstance().cacheManager;
    var isKeyPresent = await keyStore.exists(cachedNotificationKey);
    AtMetaData? atMetadata;
    // If atValue is not null, store a cached key
    if (atNotificationBuilder.atValue != null) {
      // If the cached key is already present, get the existing metadata
      // and update the new metadata.
      if (isKeyPresent) {
        atMetadata = await keyStore.getMeta(cachedNotificationKey);
      }
      var metadata = AtMetadataBuilder(
              atSign: polConnectionMetadata.fromAtSign!,
              newAtMetaData: cacheMetadata,
              existingMetaData: atMetadata)
          .build();
      await cacheManager.writeIfReached(
          cachedNotificationKey,
          () async => cachedKeyCommitId = await _storeCachedKey(
              cachedNotificationKey, metadata,
              atValue: atNotificationBuilder.atValue,
              assertedTimestamps: asserted));
      //write the latest commit id to the StatsNotificationService
      _writeStats(cachedKeyCommitId, operationType.name);
      response.data = 'data:success';
      return;
    }
    // The updateMetadata gets invoked via the update_meta verb to update the
    // cached key metadata.
    else if (isKeyPresent) {
      await cacheManager.writeIfReached(
          cachedNotificationKey,
          () async => cachedKeyCommitId = await _updateMetadata(
              cachedNotificationKey, cacheMetadata,
              assertedTimestamps: asserted));
      //write the latest commit id to the StatsNotificationService
      _writeStats(cachedKeyCommitId, operationType.name);
      response.data = 'data:success';
      return;
    }
    response.data = 'data:success';
    return;
  }

  /// Refuses, with [UnAuthorizedException], a notification [fromAtSign]'s
  /// atServer delivers whose sharedWith is not [currentAtSign], or, for a
  /// key notification, whose sharedBy is not [fromAtSign].
  static void _refuseForeignAtSigns(HashMap<String, String?> verbParams,
      {required Atsign currentAtSign, required Atsign fromAtSign}) {
    final sharedWith = verbParams[AtConstants.forAtSign]?.toAtsign();
    if (sharedWith != currentAtSign) {
      throw UnAuthorizedException(
          'Notification from $fromAtSign is for ${sharedWith ?? 'no atSign'},'
          ' not $currentAtSign');
    }
    final sharedBy = verbParams[AtConstants.atSign]?.toAtsign();
    if (sharedBy != fromAtSign) {
      throw UnAuthorizedException(sharedBy == null
          ? 'Notification from $fromAtSign is of a key with no sharedBy'
          : '$sharedBy is not authorized to send notification as $fromAtSign');
    }
  }

  /// The sender-asserted timestamps carried by this notification's
  /// :cAt/:uAt/:eAt/:aAt params, or null when none were transmitted.
  ///
  /// The derive flags are judged on the WIRE params, before this handler's
  /// metadata assembly coerces an absent ttl/ttb to 0: a notification that
  /// transmits an absolute without its relative asks the store to derive
  /// the relative the absolute implies, replacing that coerced 0. Without
  /// the flags, the coerced ttb:0 would make setTTB stamp availableAt to
  /// arrival time on the cached copy, and any derivation reading the
  /// merged metadata would treat the coercion as the sender's value.
  AtAssertedTimestamps? _assertedTimestampsFromParams(
      HashMap<String, String?> verbParams) {
    DateTime? parse(String? v) => v == null ? null : DateTime.parse(v);
    final createdAt = parse(verbParams[AtConstants.createdAt]);
    final updatedAt = parse(verbParams[AtConstants.updatedAt]);
    final expiresAt = parse(verbParams[WireParams.expiresAt]);
    final availableAt = parse(verbParams[WireParams.availableAt]);
    if (createdAt == null &&
        updatedAt == null &&
        expiresAt == null &&
        availableAt == null) {
      return null;
    }
    return AtAssertedTimestamps(
        createdAt: createdAt,
        updatedAt: updatedAt,
        expiresAt: expiresAt,
        availableAt: availableAt,
        deriveTtl: expiresAt != null && verbParams[AtConstants.ttl] == null,
        deriveTtb:
            availableAt != null && verbParams[AtConstants.ttb] == null);
  }

  Future<void> _handleAuthenticatedConnection(
      currentAtSign,
      HashMap<String, String?> verbParams,
      InboundConnectionMetadata inboundConnectionMetadata,
      Response response) async {
    if (_isText(verbParams)) {
      throw InvalidSyntaxException(textNotSupported);
    }
    // NOTE a key named without its owner is this atSign's.
    verbParams[AtConstants.atSign] ??= currentAtSign;
    final String atKey = verbParams[AtConstants.atKey]!;
    if (!isWellFormedAtKey(atKey)) {
      throw InvalidSyntaxException(
          'Notification key is not a well-formed atKey');
    }
    final String? reserved = reservedNamespaceOf(atKey);
    if (reserved != null) {
      final sharedWith = verbParams[AtConstants.forAtSign]!.toAtsign();
      throw UnAuthorizedException('Notification to $sharedWith may not use'
          ' reserved namespace ${sanitiseForLogging(reserved)}');
    }
    final bool isPublic = _isPublic(atKey);
    var keyToNotify = _getFullFormedAtKey(verbParams, isPublic: isPublic);
    refuseOverlongNotificationKey(keyToNotify,
        cached: _cachedByRecipient(verbParams));
    // Check whether the sharedBy atSign is currentAtSign and whether the connection has namespace access for APKAM. If yes allow to send notifications
    // else throw UnAuthorizedException
    bool isAuthorized = await _isAuthorizedToSendNotification(
        verbParams[AtConstants.atSign],
        currentAtSign,
        verbParams,
        keyToNotify,
        inboundConnectionMetadata);

    if (!isAuthorized) {
      throw UnAuthorizedException(
          'Connection with enrollment ID ${inboundConnectionMetadata.enrollmentId}'
          ' is not authorized to notify key: $keyToNotify');
    }
    final Atsign sharedWith = verbParams[AtConstants.forAtSign]!.toAtsign();
    if (sharedWith != currentAtSign) {
      AtSecondaryServerImpl.getInstance()
          .gatekeeper
          .requireReaches(keyToNotify, sharedWith);
    }
    final atNotificationBuilder = _populateNotificationBuilder(verbParams,
        fromAtSign: currentAtSign, isPublic: isPublic);
    // If the currentAtSign and forAtSign are same, mark as "delivered"
    if (currentAtSign == verbParams[AtConstants.forAtSign]) {
      atNotificationBuilder.notificationStatus = NotificationStatus.delivered;
    }

    AtNotification n = atNotificationBuilder.build();
    response.data = n.id;
    // NOTE an expiry already past is accepted, and the notification dropped.
    if (n.isExpired()) {
      return;
    }
    await notifMgr.notify(n,
        ephemeral: isEphemeral(verbParams),
        explicitExpiry: verbParams[AtConstants.notificationExpiresAt] != null);
  }

  /// Create (or) update the cached key.
  /// key Key to cache.
  /// AtMetadata metadata of the key.
  /// atValue value of the key to cache.
  Future<int?> _storeCachedKey(String cachedKey, AtMetaData? atMetaData,
      {String? atValue, AtAssertedTimestamps? assertedTimestamps}) async {
    var atData = AtData();
    atData.data = atValue;
    atData.metaData = atMetaData;
    if (logger.isLoggable('info')) {
      logger.info('Cached $cachedKey :  $atMetaData');
    }
    return await keyStore.put(cachedKey, atData,
        assertedTimestamps: assertedTimestamps);
  }

  Future<int?> _updateMetadata(String cachedKey, AtMetaData? atMetaData,
      {AtAssertedTimestamps? assertedTimestamps}) async {
    if (logger.isLoggable('info')) {
      logger.info('Updating the metadata of $cachedKey');
    }
    return await keyStore.putMeta(cachedKey, atMetaData,
        assertedTimestamps: assertedTimestamps);
  }

  ///Removes the cached key from the keystore. [deletedAt] is the origin's
  ///deletion time (transmitted as the delete notification's :uAt:),
  ///recorded as the DELETE commit entry's opTime.
  Future<int?> _removeCachedKey(String cachedKey, {DateTime? deletedAt}) async {
    var metadata = await keyStore.getMeta(cachedKey);
    if (metadata != null && metadata.isCascade == true) {
      if (logger.isLoggable('info')) {
        logger.info('Removed cached key $cachedKey');
      }
      return await keyStore.remove(cachedKey, deletedAt: deletedAt);
    } else {
      return null;
    }
  }

  int? _getIntParam(String? arg) {
    if (arg == null) {
      return null;
    }
    return int.parse(arg);
  }

  /// Sends the latest commitId to the StatsNotificationService, logging
  /// rather than passing on any failure, since the notification has already
  /// been answered.
  void _writeStats(int? cachedKeyCommitId, String? operationType) {
    if (cachedKeyCommitId != null) {
      unawaited(AtSecondaryServerImpl.getInstance()
          .statsNotificationService
          .writeStatsToMonitor(
              latestCommitID: '$cachedKeyCommitId',
              operationType: operationType)
          .catchError((Object e) => logger
              .severe('$e while writing stats after a cached key changed')));
    }
  }

  static bool _isText(HashMap<String, String?> verbParams) =>
      SecondaryUtil.getMessageType(verbParams[AtConstants.messageType]) ==
      MessageType.text;

  /// Performs the validations on the notification verb params
  void _validateNotifyVerbParams(HashMap<String, String?> verbParams) {
    if (verbParams[AtConstants.strategy] == 'latest' &&
        verbParams[AtConstants.notifier] == null) {
      throw InvalidSyntaxException(
          'For Strategy latest, notifier cannot be null');
    }
  }

  /// Populates the [AtNotificationBuilder] object to construct the AtNotification
  /// object from the verbParams
  AtNotificationBuilder _populateNotificationBuilder(
      HashMap<String, String?> verbParams,
      // fromAtSign represents who sent the notification
      {required Atsign fromAtSign,
      required bool isPublic}) {
    if (verbParams[AtConstants.id] != null &&
        verbParams[AtConstants.id]!.isNotEmpty) {
      atNotificationBuilder.id = verbParams[AtConstants.id];
    }
    atNotificationBuilder = atNotificationBuilder
      ..toAtSign = (verbParams[AtConstants.forAtSign] ?? '').toAtsign()
      ..fromAtSign = fromAtSign
      ..notificationDateTime = DateTime.now().toUtcMillisecondsPrecision()
      ..notification = _getFullFormedAtKey(verbParams, isPublic: isPublic)
      ..opType = getOperationType(verbParams[AtConstants.operation])
      ..priority = SecondaryUtil.getNotificationPriority(
          verbParams[AtConstants.priority])
      ..messageType = getMessageType(verbParams[AtConstants.messageType])
      ..notificationStatus = NotificationStatus.queued
      ..atMetaData = _metadataFromParams(verbParams, isPublic: isPublic)
      ..type = _getNotificationType(
          (verbParams[AtConstants.forAtSign] ?? '').toAtsign(),
          AtSecondaryServerImpl.getInstance().currentAtSign)
      ..ttl =
          getNotificationExpiryInMillis(verbParams[AtConstants.ttlNotification])
      ..expiresAt = setsOwnExpiry(verbParams)
          ? notificationExpiresAt(
              verbParams, atNotificationBuilder.notificationDateTime!)
          : null
      ..atValue = verbParams[AtConstants.atValue];
    atNotificationBuilder.strategy =
        _getStrategy(verbParams[AtConstants.strategy]);
    atNotificationBuilder.notifier = _getNotifier(
        verbParams[AtConstants.notifier],
        _getStrategy(verbParams[AtConstants.strategy]));
    // For strategy latest, if depth is null, default it to 1.
    // For strategy all, depth is not considered.
    atNotificationBuilder.depth =
        (_getIntParam(verbParams[AtConstants.latestN]) != null)
            ? _getIntParam(verbParams[AtConstants.latestN])
            : 1;
    return atNotificationBuilder;
  }

  /// The metadata a notify command's [verbParams] give the notification, and
  /// so the recipient.
  static AtMetaData _metadataFromParams(HashMap<String, String?> verbParams,
      {required bool isPublic}) {
    var atMetadata = AtMetaData()
      ..createdBy = AtSecondaryServerImpl.getInstance().currentAtSign;
    // If operation type is update, set value and ttr to cache a key
    // If operation type is delete, set ttr when not null to delete the cached key.
    int? ttrMillis = _getTimeToRefresh(verbParams[AtConstants.ttr]);
    if (SecondaryUtil.getOperationType(verbParams[AtConstants.operation]) ==
                OperationType.update &&
            (ttrMillis != null && verbParams[AtConstants.atValue] != null) ||
        SecondaryUtil.getOperationType(verbParams[AtConstants.operation]) ==
                OperationType.delete &&
            ttrMillis != null) {
      atMetadata.ttr = ttrMillis;
      atMetadata.isCascade =
          _getCascadeDelete(verbParams[AtConstants.ccd], ttrMillis);
    }
    atMetadata.ttb = AtMetadataUtil.validateTTB(verbParams[AtConstants.ttb]);
    atMetadata.ttl = AtMetadataUtil.validateTTL(verbParams[AtConstants.ttl]);

    if (verbParams[AtConstants.sharedKeyEncrypted] != null) {
      atMetadata.sharedKeyEnc = verbParams[AtConstants.sharedKeyEncrypted];
    }
    if (verbParams[AtConstants.sharedWithPublicKeyCheckSum] != null) {
      atMetadata.pubKeyCS = verbParams[AtConstants.sharedWithPublicKeyCheckSum];
    }
    if (verbParams[AtConstants.sharedWithPublicKeyHash].isNotNullOrEmpty &&
        verbParams[AtConstants.sharedWithPublicKeyHashingAlgo]
            .isNotNullOrEmpty) {
      atMetadata.pubKeyHash = PublicKeyHash(
          verbParams[AtConstants.sharedWithPublicKeyHash]!,
          verbParams[AtConstants.sharedWithPublicKeyHashingAlgo]!);
    }
    if (verbParams[AtConstants.encryptingKeyName] != null) {
      atMetadata.encKeyName = verbParams[AtConstants.encryptingKeyName];
    }
    if (verbParams[AtConstants.encryptingAlgo] != null) {
      atMetadata.encAlgo = verbParams[AtConstants.encryptingAlgo];
    }
    if (verbParams[AtConstants.ivOrNonce] != null) {
      atMetadata.ivNonce = verbParams[AtConstants.ivOrNonce];
    }
    if (verbParams[AtConstants.sharedKeyEncryptedEncryptingKeyName] != null) {
      atMetadata.skeEncKeyName =
          verbParams[AtConstants.sharedKeyEncryptedEncryptingKeyName];
    }
    if (verbParams[AtConstants.sharedKeyEncryptedEncryptingAlgo] != null) {
      atMetadata.skeEncAlgo =
          verbParams[AtConstants.sharedKeyEncryptedEncryptingAlgo];
    }
    if (verbParams[AtConstants.immutable] != null) {
      atMetadata.immutable =
          SecondaryUtil.getBoolFromString(verbParams[AtConstants.immutable]);
    }
    // Sender-asserted timestamps (:cAt/:uAt/:eAt/:aAt) — carried on the
    // notification so a cached key on this side can be stored with the
    // ORIGIN's values rather than rederiving them on this server's clock.
    // The grammar pins them to ISO 8601 UTC.
    if (verbParams[AtConstants.createdAt] != null) {
      atMetadata.createdAt = DateTime.parse(verbParams[AtConstants.createdAt]!);
    }
    if (verbParams[AtConstants.updatedAt] != null) {
      atMetadata.updatedAt = DateTime.parse(verbParams[AtConstants.updatedAt]!);
    }
    if (verbParams[WireParams.expiresAt] != null) {
      atMetadata.expiresAt = DateTime.parse(verbParams[WireParams.expiresAt]!);
    }
    if (verbParams[WireParams.availableAt] != null) {
      atMetadata.availableAt =
          DateTime.parse(verbParams[WireParams.availableAt]!);
    }
    // Arrives base64(JSON)-encoded on the wire; decodeAppMetadata also
    // maps an absent param (or the literal 'null') to null.
    try {
      atMetadata.appMetadata =
          Metadata.decodeAppMetadata(verbParams[AtConstants.appMetadata]);
    } on FormatException catch (e) {
      throw InvalidSyntaxException(
          'invalid ${AtConstants.appMetadata}: ${e.message}');
    }
    atMetadata.isEncrypted = getIsEncrypted(verbParams[AtConstants.isEncrypted],
        isPublic: isPublic);
    return atMetadata;
  }

  /// Returns the [OperationType] enum for the given string representation
  /// of operation type
  ///
  /// If null or empty string is passed, defaults to [OperationType.update]
  @visibleForTesting
  OperationType getOperationType(String? operationType) {
    return SecondaryUtil.getOperationType(operationType);
  }

  /// Returns the [MessageType] enum for the given string representation
  /// of message type
  ///
  /// If null or empty string is passed, defaults to [MessageType.key]
  @visibleForTesting
  MessageType getMessageType(String? messageType) {
    return SecondaryUtil.getMessageType(messageType);
  }

  /// Checks if the strategy is null or empty.
  /// If null or empty, returns default strategy - all
  ///
  /// The parser allows only the strategies `all` and `latest`.
  String _getStrategy(String? strategy) {
    if (strategy == null || strategy.isEmpty) {
      strategy = 'all';
    }
    return strategy;
  }

  /// Returns the notifier for the given strategy
  ///
  /// If strategy is 'ALL', the default notifier is 'SYSTEM'
  ///
  /// If strategy is 'LATEST', the user have to populate the notifier; failing
  /// to populated notifier throws InvalidSyntaxException which is validated in
  /// 'validateNotifyVerbParams' method in this class.
  String _getNotifier(String? notifier, String strategy) {
    if ((notifier == null || notifier.isEmpty) && strategy == 'all') {
      notifier = AtConstants.system;
    }
    return notifier!;
  }

  /// How long from its creation an ephemeral notification may live.
  static const ephemeralMaxLifetime = Duration(minutes: 2);

  /// Whether [verbParams] ask for an ephemeral notification, one no atServer
  /// stores.
  static bool isEphemeral(HashMap<String, String?> verbParams) =>
      verbParams[AtConstants.ephemeral] != null;

  /// Whether [verbParams] set the notification's expiry, through `eAtn` or
  /// `eph`, rather than leaving the builder to derive it from `ttln`.
  static bool setsOwnExpiry(HashMap<String, String?> verbParams) =>
      verbParams[AtConstants.notificationExpiresAt] != null ||
      isEphemeral(verbParams);

  /// Refuses, naming the fields, `eAtn` with `ttln`, and `eph` with `ttr` or
  /// `ccd`, which would make a recipient keep a cached copy, or with
  /// `delete`, which keeps recipients' cached copies consistent and so must
  /// be stored and retried.
  static void refuseConflictingLifetime(HashMap<String, String?> verbParams) {
    if (verbParams[AtConstants.notificationExpiresAt] != null &&
        verbParams[AtConstants.ttlNotification] != null) {
      throw InvalidSyntaxException('eAtn and ttln cannot both be given');
    }
    if (isEphemeral(verbParams)) {
      if (SecondaryUtil.getOperationType(verbParams[AtConstants.operation]) ==
          OperationType.delete) {
        throw InvalidSyntaxException('eph does not take delete');
      }
      for (final field in [AtConstants.ttr, AtConstants.ccd]) {
        if (verbParams[field] != null) {
          throw InvalidSyntaxException('eph does not take $field');
        }
      }
    }
  }

  /// When a notification [verbParams] describe expires: `eAtn` as given,
  /// else [createdAt] plus `ttln`, and no more than [ephemeralMaxLifetime]
  /// after [createdAt] when `eph` is set.
  static DateTime notificationExpiresAt(
      HashMap<String, String?> verbParams, DateTime createdAt) {
    final eAtn = verbParams[AtConstants.notificationExpiresAt];
    final expiresAt = eAtn != null
        ? DateTime.parse(eAtn)
        : createdAt.add(Duration(
            milliseconds: getNotificationExpiryInMillis(
                verbParams[AtConstants.ttlNotification])));
    final cap = createdAt.add(ephemeralMaxLifetime);
    return isEphemeral(verbParams) && expiresAt.isAfter(cap) ? cap : expiresAt;
  }

  /// Returns the notification expiry duration in milliseconds
  ///
  /// Accepts the string representation and converts to integer
  ///
  /// Throws [InvalidSyntaxException] if a negative value or any string
  /// that contains other than numbers is passed
  ///
  /// If null or empty string is passed, defaults [AtSecondaryConfig.notificationExpiryInMins]
  static int getNotificationExpiryInMillis(String? notificationExpiryDuration) {
    int notificationExpiryMillis = 0;
    if (notificationExpiryDuration == null ||
        notificationExpiryDuration == '0') {
      notificationExpiryMillis =
          Duration(minutes: AtSecondaryConfig.notificationExpiryInMins)
              .inMilliseconds;
      return notificationExpiryMillis;
    }
    return AtMetadataUtil.validateTTL(notificationExpiryDuration);
  }

  static int? _getTimeToRefresh(String? ttr) {
    if (ttr == null || ttr.isEmpty) {
      return null;
    }
    return AtMetadataUtil.validateTTR(int.parse(ttr));
  }

  static bool? _getCascadeDelete(String? cascadeDelete, int? ttrMillis) {
    if (ttrMillis != null) {
      return AtMetadataUtil.validateCascadeDelete(
          ttrMillis, AtMetadataUtil.getBoolVerbParams(cascadeDelete));
    }
    return false;
  }

  NotificationType _getNotificationType(String toAtSign, String currentAtSign) {
    if (toAtSign == currentAtSign) {
      return NotificationType.received;
    }
    return NotificationType.sent;
  }

  static bool _isPublic(String atKey) => atKey.startsWith('public:');

  @visibleForTesting
  static bool getIsEncrypted(String? isEncryptedStr, {required bool isPublic}) {
    if (isPublic) {
      return false;
    }
    // respect the 'false' value if one was supplied
    if (isEncryptedStr != null && isEncryptedStr.toLowerCase() == 'false') {
      return false;
    }
    // At this point, has to return true for legacy reasons. See #1944
    return true;
  }

  /// Whether the recipient caches a notification sent with [verbParams].
  bool _cachedByRecipient(
          HashMap<String, String?> verbParams) =>
      cachedByRecipient(
          hasTtr: verbParams[AtConstants.ttr] != null,
          isDelete: getOperationType(verbParams[AtConstants.operation]) ==
              OperationType.delete);

  String _getFullFormedAtKey(HashMap<String, String?> verbParam,
      {required bool isPublic}) {
    // NOTE a public: key is named without its recipient.
    if (isPublic) {
      return '${verbParam[AtConstants.atKey]}${verbParam[AtConstants.atSign]}';
    }
    return '${verbParam[AtConstants.forAtSign]}:${verbParam[AtConstants.atKey]}${verbParam[AtConstants.atSign]}';
  }

  Future<bool> _isAuthorizedToSendNotification(
      String? sharedBy,
      String currentAtSign,
      HashMap<String, String?> verbParams,
      String keyToNotify,
      InboundConnectionMetadata connectionMetadata) async {
    if (sharedBy != currentAtSign) {
      throw UnAuthorizedException(
          '${verbParams[AtConstants.atSign]} is not authorized to send notification as $currentAtSign');
    }
    return await super.isAuthorized(connectionMetadata, atKey: keyToNotify);
  }
}
