import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client_manager.dart';
import 'package:at_secondary/src/notification/notification_manager_impl.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:at_utils/at_logger.dart';
import 'package:meta/meta.dart';

/// What a refresh did with a cached copy, by the name its summary counts it
/// under.
enum CopyRefresh {
  valueUnchanged,
  valueChanged,
  deletedByRemote,
  refusedDeleted,
  exceptionFromRemote,
  leftoversDeleted,
  writeFailed
}

class CacheUpdateResult {
  final bool newEntry, dataChanged, metadataChanged;

  CacheUpdateResult({
    required this.newEntry,
    required this.dataChanged,
    required this.metadataChanged,
  });
}

class AtCacheManager {
  /// This atServer's atSign
  final Atsign atSign;
  final AtKeyValueStore<String, AtData, AtMetaData?> keyStore;
  final OutboundClientManager outboundClientManager;
  final NotificationManager notificationManager;

  final logger = AtSignLogger('AtCacheManager');

  final _dummyInboundConnection = DummyInboundConnection();

  AtCacheManager(
    String atSign,
    this.keyStore,
    this.outboundClientManager,
    this.notificationManager,
  ) : atSign = atSign.toAtsign();

  /// Returns a List of keyNames of all cached records due to refresh
  Future<List<String>> getKeyNamesToRefresh() async {
    List<String> keysList =
        await (await keyStore.getKeys(regex: r'cached\:')).toList();
    var cachedKeys = <String>[];

    var nowInEpoch = DateTime.now().millisecondsSinceEpoch;
    var itr = keysList.iterator;
    while (itr.moveNext()) {
      var key = itr.current;
      logger.finer("getKeyNamesToRefresh : Checking $key");

      AtMetaData? metadata = await keyStore.getMeta(key);

      if (metadata == null) {
        // Should never be true. Log a warning.
        logger.warning('getKeyNamesToRefresh: Null metadata for $key');
        continue;
      }

      if (metadata.ttr == null || metadata.ttr == 0) {
        // ttr of null or 0 means "do not cache"
        // Technically, we should NEVER have this situation
        // However, we do, because of history
        // Log a warning, but continue
        logger.warning(
            'getKeyNamesToRefresh: for $key the ttr is null or zero - should not be in cache');
      }

      // If metadata.availableAt is in the future, key's TTB is not met, we should not refresh
      if (metadata.availableAt != null &&
          metadata.availableAt!.millisecondsSinceEpoch >= nowInEpoch) {
        logger.finer("getKeyNamesToRefresh : $key not yet available");
        continue;
      }

      // If metadata.expiresAt is in the past, key's TTL is expired, we should not refresh.
      // TODO Should we actually remove it at this point?
      if (metadata.expiresAt != null &&
          nowInEpoch >= metadata.expiresAt!.millisecondsSinceEpoch) {
        logger.finer("getKeyNamesToRefresh : $key has expired");
        continue;
      }

      // Is this cached key supposed to auto-refresh? -1 means no, you can cache indefinitely.
      if (metadata.ttr == -1) {
        logger.finer("getKeyNamesToRefresh : $key ttr is -1");
        continue;
      }

      // Is it time to refresh yet?
      if (metadata.refreshAt != null &&
          metadata.refreshAt!.millisecondsSinceEpoch > nowInEpoch) {
        logger.finer(
            "getKeyNamesToRefresh : $key refreshAt (${metadata.refreshAt}) not yet reached");
        continue;
      }

      if (metadata.refreshAt == null &&
          metadata.ttr != null &&
          metadata.ttr! > 0) {
        // We've got a real ttr but no refreshAt - this is technically an illegal state
        // Log a warning, as the cache refresh job can deal with it
        logger.warning(
            'getKeyNamesToRefresh: for $key the ttr is ${metadata.ttr} - but refreshAt is null');
      }

      logger.finer("adding $key to list of key names to refresh");
      cachedKeys.add(key);
    }
    return cachedKeys;
  }

  /// Looks up the value of a key on another atServer. Figures out whether to use
  /// * an unauthenticated lookup (for a cachedKeyName / that starts with `cached:public:`)
  /// * or an authenticated lookup (for a cachedKeyName / that starts with `cached:@myAtSign:`)
  ///
  /// If [maintainCache] is set to true, then remoteLookUp will update the cache as required:
  ///   * If we get a KeyNotFoundException or a 'null' response, delete from the cache
  ///     (except for encryption public keys e.g. publickey@alice)
  ///   * If we get a NotAcceptedException, delete from the cache (with the same
  ///     exception)
  ///   * If we get a valid response with a ttr, update the cache, unless this
  ///     atSign's gate has stopped reaching the owner of a `cached:@myAtSign:`
  ///     key there: then delete from the cache
  ///   * If we get a valid response with no ttr, or a ttr of 0, cache nothing and
  ///     delete any `cached:public:` copy (except for encryption public keys,
  ///     which are cached with a ttr of -1)
  ///
  /// Throws [NotAcceptedException], before connecting, when this atSign's gate
  /// does not reach the owner of a `cached:@myAtSign:` key there.
  ///
  /// Note: This method will always use the lookup operation 'all', so that it can fully update the cache.
  Future<AtData?> remoteLookUp(String cachedKeyName,
      {bool maintainCache = false}) async {
    cachedKeyName = canonicalAtKey(cachedKeyName);
    logger.info("remoteLookUp: $cachedKeyName");
    if (!cachedKeyName.startsWith('cached:')) {
      throw IllegalArgumentException(
          'AtCacheManager.remoteLookUp called with invalid cachedKeyName $cachedKeyName');
    }

    String? remoteResponse;
    String? remoteKeyName;
    try {
      if (cachedKeyName.startsWith('cached:public:')) {
        remoteKeyName = cachedKeyName.replaceAll('cached:public:', '');
        remoteResponse =
            await _remoteLookUp('all:$remoteKeyName', handshakeRequired: false);
      } else if (cachedKeyName.startsWith('cached:$atSign')) {
        remoteKeyName = cachedKeyName.replaceAll('cached:$atSign:', '');
        final Atsign owner =
            remoteKeyName.substring(remoteKeyName.indexOf('@')).toAtsign();
        AtSecondaryServerImpl.getInstance()
            .gatekeeper
            .requireReaches(remoteKeyName, owner);
        remoteResponse =
            await _remoteLookUp('all:$remoteKeyName', handshakeRequired: true);
      } else {
        throw IllegalArgumentException(
            'remoteLookup called with invalid cachedKeyName $cachedKeyName');
      }
    } on KeyNotFoundException {
      if (maintainCache) {
        logger.info(
            'remoteLookUp: KeyNotFoundException while looking up $remoteKeyName');
        if (!cachedKeyName.startsWith('cached:public:publickey@')) {
          await delete(cachedKeyName);
        }
      } else {
        logger.info(
            'remoteLookUp: KeyNotFoundException while looking up $remoteKeyName'
            ' - but maintainCache is false, so leaving $cachedKeyName in cache');
      }
      rethrow;
    } on NotAcceptedException {
      if (maintainCache &&
          !cachedKeyName.startsWith('cached:public:publickey@')) {
        logger.info('remoteLookUp: looking up $remoteKeyName was not accepted,'
            ' so removing any $cachedKeyName');
        await delete(cachedKeyName);
      }
      rethrow;
    }

    // OutboundMessageListener will throw exceptions upon any 'error:' responses, malformed response, or timeouts
    // So we only have to worry about 'data:' response here
    remoteResponse = remoteResponse!.replaceFirst(RegExp('^data:'), '');
    if (remoteResponse == 'null') {
      if (maintainCache) {
        logger.info(
            'remoteLookUp: String value of "null" response while looking up $remoteKeyName');
        if (!cachedKeyName.startsWith('cached:public:publickey@')) {
          await delete(cachedKeyName);
        }
      } else {
        logger.info(
            'remoteLookUp: String value of "null" response while looking up $remoteKeyName'
            ' - but maintainCache is false, so leaving $cachedKeyName in cache');
      }
      throw KeyNotFoundException(
          "remoteLookUp: remote atServer returned String value 'null' for $remoteKeyName");
    }

    AtData atData = AtData().fromJson(jsonDecode(remoteResponse));

    // We only cache other people's stuff
    if (cachedKeyName.endsWith(atSign)) {
      // TODO Why would we ever do a 'remote' lookup on our own stuff?
      logger.warning(
          'Bizarrely, we did a remoteLookup of our own data $remoteKeyName');
    } else {
      if (maintainCache) {
        late bool shouldCache;
        logger.info(
            'remoteLookUp: Successfully looked up $remoteKeyName - updating cache for $cachedKeyName');
        if (atData.metaData == null) {
          // No metaData? Should never happen. don't cache
          shouldCache = false;
          logger.severe(
              'No metadata in remote response for $remoteKeyName - will not cache');
        } else if (atData.metaData!.ttr == 0 || atData.metaData!.ttr == null) {
          // ttr of zero or null means 'do not cache' according to the spec,
          // except for another atSign's encryption public key
          if (cachedKeyName.startsWith('cached:public:publickey@')) {
            shouldCache = true;
            atData.metaData!.ttr = -1;
          } else {
            shouldCache = false;
            if (isCopyNotKept(cachedKeyName, atData.metaData)) {
              await delete(cachedKeyName);
            }
          }
        } else {
          // We have a ttr with a positive or negative value - we're good to cache it
          shouldCache = true;
        }
        if (shouldCache) {
          await writeIfReached(
              cachedKeyName, () => put(cachedKeyName, atData));
        }
      } else {
        logger.info(
            'remoteLookUp: Successfully looked up $remoteKeyName - but maintainCache is false, so not adding to cache');
      }
    }

    return atData;
  }

  /// Brings the cached copy [cachedKeyName] up to date with the atServer it
  /// is from, or removes it when that atServer no longer has the record, when
  /// it does not accept the lookup, when this atSign's gate no longer reaches
  /// the copy's owner, or when [isCopyNotKept]. Returns null when there is no
  /// copy.
  Future<CopyRefresh?> refresh(String cachedKeyName) async {
    final AtData? oldValue =
        await get(cachedKeyName, applyMetadataRules: false);
    if (oldValue == null) {
      return null;
    }
    if (isCopyNotKept(cachedKeyName, oldValue.metaData)) {
      await delete(cachedKeyName);
      return CopyRefresh.leftoversDeleted;
    }

    AtData? newValue;

    try {
      newValue = await remoteLookUp(cachedKeyName, maintainCache: false);
    } on KeyNotFoundException {
      await delete(cachedKeyName);
      return CopyRefresh.deletedByRemote;
    } on NotAcceptedException {
      await delete(cachedKeyName);
      return CopyRefresh.refusedDeleted;
    } catch (e) {
      logger.info(
          "Exception while trying to get latest value for $cachedKeyName : $e");
      return CopyRefresh.exceptionFromRemote;
    }
    // If new value is null, it means it no longer exists. We need to remove it from our cache.
    if (newValue == null) {
      await delete(cachedKeyName);
      return CopyRefresh.deletedByRemote;
    }

    if (isCopyNotKept(cachedKeyName, newValue.metaData)) {
      await delete(cachedKeyName);
      return CopyRefresh.leftoversDeleted;
    }

    final bool unchanged = oldValue.data == newValue.data;
    // An unchanged copy is written only when its ttr lets it be served,
    // so that its refreshAt moves on and it is served again
    if (unchanged && !_servable(newValue.metaData)) {
      return CopyRefresh.valueUnchanged;
    }
    final bool kept;
    try {
      kept = await writeIfReached(
          cachedKeyName, () => put(cachedKeyName, newValue!));
    } catch (e) {
      logger.warning('Failed to write the refreshed $cachedKeyName : $e');
      return CopyRefresh.writeFailed;
    }
    if (!kept) {
      return CopyRefresh.refusedDeleted;
    }
    if (unchanged) {
      return CopyRefresh.valueUnchanged;
    }
    logger.finer('Updated $cachedKeyName with $newValue');
    return CopyRefresh.valueChanged;
  }

  /// Has [write] store the cached copy [cachedKeyName], and returns whether the
  /// copy is kept: while this atSign's gate does not reach its owner there,
  /// nothing is written and any copy is deleted.
  Future<bool> writeIfReached(
      String cachedKeyName, Future<void> Function() write) async {
    if (_reachesOwnerOf(cachedKeyName)) {
      await write();
      // NOTE asked again after the write: [deleteCopiesNotReached] has not seen
      // a copy that is stored after it listed them.
      if (_reachesOwnerOf(cachedKeyName)) {
        return true;
      }
    }
    logger.info("writeIfReached: this atSign's gate does not reach the owner of"
        ' $cachedKeyName, so it is not cached');
    await delete(cachedKeyName);
    return false;
  }

  /// Deletes each cached copy whose owner this atSign's gate does not reach
  /// there, whether or not the copy has expired or become available. A copy
  /// that cannot be deleted is logged, and the others still are.
  Future<void> deleteCopiesNotReached() async {
    final List<String> names;
    try {
      names = await (await keyStore.scanKeys(const KeyPattern(),
              includeExpired: true))
          .where((name) => name.startsWith('cached:$atSign:'))
          .toList();
    } catch (e) {
      logger.severe('Failed to list the cached copies, so those the gate no'
          ' longer reaches stay : $e');
      return;
    }
    for (final String name in names) {
      try {
        if (!_reachesOwnerOf(name)) {
          await delete(name);
          // NOTE a keystore may delete without giving way to other exchanges,
          // and there may be thousands of copies.
          await Future<void>.delayed(Duration.zero);
        }
      } catch (e) {
        logger.warning('Failed to delete $name, a copy the gate may no longer'
            ' reach : $e');
      }
    }
  }

  /// Whether this atSign's gate reaches the owner of the copy [cachedKeyName]
  /// where it lives. A `cached:public:` copy is outside the gate.
  bool _reachesOwnerOf(String cachedKeyName) {
    final String name = canonicalAtKey(cachedKeyName);
    if (!name.startsWith('cached:$atSign:')) {
      return true;
    }
    final String keyName = name.substring('cached:$atSign:'.length);
    return AtSecondaryServerImpl.getInstance().gatekeeper.admits(
        keyName, keyName.substring(keyName.indexOf('@')).toAtsign());
  }

  /// Whether a copy with [metaData] is ever served: only one whose ttr is -1,
  /// or positive and so gives it a refreshAt.
  static bool _servable(AtMetaData? metaData) {
    final int? ttr = metaData?.ttr;
    return ttr != null && (ttr == -1 || ttr > 0);
  }

  /// Whether [cachedKeyName] is a copy this atServer no longer keeps: a copy
  /// of another atSign's public record that carries no ttr, or a ttr of 0,
  /// other than its encryption public key.
  static bool isCopyNotKept(String cachedKeyName, AtMetaData? metaData) {
    final String name = canonicalAtKey(cachedKeyName);
    return name.startsWith('cached:public:') &&
        !name.startsWith('cached:public:publickey@') &&
        (metaData?.ttr == null || metaData?.ttr == 0);
  }

  /// Fetch the currently cached value, if any.
  /// * If [applyMetadataRules] is false, return whatever is found in the [keyStore]
  /// * If [applyMetadataRules] is true, then use [SecondaryUtil.isActiveKey] to check
  ///   * Is this record 'active' i.e. it is non-null, it's been 'born', and it is still 'alive'
  ///   * Is it cacheable indefinitely (ttr == -1) or have we not yet reached its 'refreshAt' timestamp?
  Future<AtData?> get(String cachedKeyName,
      {required bool applyMetadataRules}) async {
    logger.info("get: $cachedKeyName");
    if (!cachedKeyName.startsWith('cached:')) {
      throw IllegalArgumentException(
          'AtCacheManager.get called with invalid cachedKeyName $cachedKeyName');
    }

    if (!await keyStore.exists(cachedKeyName)) {
      return null;
    }
    var atData = await keyStore.get(cachedKeyName);
    if (atData == null) {
      return null;
    }

    // If not applying the metadata rules, just return what we found
    if (!applyMetadataRules) {
      return atData;
    }

    var isActive = SecondaryUtil.isActiveKey(atData);
    if (!isActive) {
      return null;
    }

    // ttr of -1 means the recipient has permission to cache it forever
    if (atData.metaData?.ttr == -1) {
      return atData;
    }
    var refreshAt = atData.toJson()['metaData']['refreshAt'];
    if (refreshAt != null) {
      refreshAt = DateTime.parse(refreshAt).toUtc().millisecondsSinceEpoch;
      var now = DateTime.now().millisecondsSinceEpoch;
      if (now <= refreshAt) {
        return atData;
      }
    }
    return null;
  }

  /// Delete cached record, if there is one; nothing is committed when there
  /// is not
  Future<void> delete(String cachedKeyName) async {
    logger.info("delete: $cachedKeyName");
    if (!cachedKeyName.startsWith('cached:')) {
      throw IllegalArgumentException(
          'AtCacheManager.delete called with invalid cachedKeyName $cachedKeyName');
    }
    if (!await keyStore.exists(cachedKeyName)) {
      return;
    }

    try {
      await keyStore.remove(cachedKeyName);
    } on KeyNotFoundException {
      logger.warning(
          'remove operation - key $cachedKeyName does not exist in keystore');
    }
  }

  /// Update the cached data.
  ///
  /// If the cached key name starts with 'cached:public:publickey@' then it
  /// has special handling logic - see [putCachedPublicKey]
  Future<CacheUpdateResult> put(String cachedKeyName, AtData atData) async {
    cachedKeyName = canonicalAtKey(cachedKeyName);
    logger.info("put: $cachedKeyName");
    if (!cachedKeyName.startsWith('cached:')) {
      throw IllegalArgumentException(
          'AtCacheManager.put called with invalid cachedKeyName $cachedKeyName');
    }
    if (cachedKeyName.endsWith(atSign)) {
      throw IllegalArgumentException(
          'AtCacheManager.put called with invalid cachedKeyName $cachedKeyName - we do not re-cache our own data');
    }

    // For everything other than 'cached:public:publickey@atSign' just put it into the key store
    AtData? existingAtData;
    if (await keyStore.exists(cachedKeyName)) {
      existingAtData = await keyStore.get(cachedKeyName);
    }

    if (!cachedKeyName.startsWith('cached:public:publickey@')) {
      await keyStore.put(cachedKeyName, atData,
          assertedTimestamps: _assertedFromRemote(atData.metaData));
      if (existingAtData == null) {
        return CacheUpdateResult(
          newEntry: true,
          dataChanged: true,
          metadataChanged: true,
        );
      } else {
        bool dataChanged = false;
        bool metadataChanged = false;
        // existing cached entry - check (1) has data changed (2) has metadata changed
        if (existingAtData.data != atData.data) {
          dataChanged = true;
        }
        if (existingAtData.metaData != atData.metaData) {
          metadataChanged = true;
        }
        return CacheUpdateResult(
          newEntry: false,
          dataChanged: dataChanged,
          metadataChanged: metadataChanged,
        );
      }
    } else {
      return putCachedPublicKey(cachedKeyName, atData, existingAtData);
    }
  }

  /// For publickey@atSign, we need to do some more stuff.
  ///
  /// We have two things to take care of
  /// - a) If it's not currently in the cache, then just update the cache and return
  /// - b) It is currently in the cache, but is unchanged - nothing to do
  /// - c) It is currently in the cache, and has changed
  ///
  /// If the data (public encryption key of another atSign) has actually
  /// changed, then we need to update the cache
  /// - in fact we're going to remove the current key from the keystore,
  ///   and create the new one, so that we get the correct 'createdAt'
  ///   value
  @visibleForTesting
  Future<CacheUpdateResult> putCachedPublicKey(
    String cachedKeyName,
    AtData atData,
    AtData? existingAtData,
  ) async {
    Atsign otherAtSign =
        cachedKeyName.replaceFirst('cached:public:publickey@', '@').toAtsign();
    try {
      // 1) If it's not currently in the cache, then just update the cache and return
      if (!await keyStore.exists(cachedKeyName)) {
        atData.metaData!.ttr = -1;
        await keyStore.put(cachedKeyName, atData);
        return CacheUpdateResult(
          newEntry: true,
          dataChanged: true,
          metadataChanged: true,
        );
      }

      // 2) It is currently in the cache
      // If the data (public encryption key of another atSign) has actually changed, then we need to update the cache
      // If the data has not changed, then we don't need to do anything
      bool publicKeyChanged = false;
      bool metadataChanged = false;
      if (existingAtData != null) {
        // If existing value in cache
        // ⁃	fetch it, and compare its value with the new value
        // We're only setting the 'publicKeyChanged' flag to true IFF
        // 1) We previously had real data and we also have some new real data (not null, nor the literal value 'null')
        // 2) The data is actually different
        if (atData.data != null &&
            atData.data != 'null' &&
            existingAtData.data != atData.data) {
          publicKeyChanged = true;
        }

        metadataChanged = atData.metaData != existingAtData.metaData;
      }
      if (!publicKeyChanged) {
        // nothing's changed, nothing more to do, just return
        return CacheUpdateResult(
          newEntry: false,
          dataChanged: false,
          metadataChanged: false,
        );
      } else {
        // Key has actually changed - we have things to do
        await _handleOthersPublicKeyHasChanged(
          otherAtSign,
          cachedKeyName,
          atData,
          existingAtData!,
        );

        return CacheUpdateResult(
          newEntry: false,
          dataChanged: publicKeyChanged,
          metadataChanged: metadataChanged,
        );
      }
    } catch (e, st) {
      logger.severe(
          'Exception when handling public key changed event for $otherAtSign : $e\n$st');
      rethrow;
    }
  }

  /// If the value of a cached:public:publickey@atSign has changed, we are dealing with the aftermath of an
  /// atServer reset where the owner has re-onboarded with a different encryption keypair.
  /// <p/>
  ///
  /// When that happens, we need to do some stuff in this atServer's keyValueStore so that
  /// some client for this atSign can know that it needs to cut a new shared encryption key
  /// (or, if client library supports it, reuse the old shared encryption key)
  /// and share it with the other atSign. (Context: sharing a shared encryption key involves
  /// encrypting it with the other atSign's encryption public key)
  /// <p/>
  ///
  /// In essence, this is the server providing the minimum crude signal to
  /// clients that there has been a public key change, and they probably need
  /// to do something.
  /// As we extend the client libraries to understand these post-reset
  /// scenarios better, they can be smarter but right now all client libraries
  /// know that they first check if there is a shared key, and if not then they
  /// create one.
  Future<void> _handleOthersPublicKeyHasChanged(
    Atsign otherAtSign,
    String cachedKeyName,
    AtData atData,
    AtData existingAtData,
  ) async {
    logger.warning('Public key $cachedKeyName has changed');

    // First and most important - create a record that this has happened; this
    // is so that clients have a standardized way to know that another atSign
    // has changed its public key and take appropriate actions as it wishes.
    final event = AtSignPKChangedEvent(otherAtSign);

    // store the event for retrieval by clients
    int nowMicros = DateTime.now().microsecondsSinceEpoch;
    String keyName = '$nowMicros.events'
        '.${AtConstants.atServerReservedNamespace}'
        '@${atSign.withoutAt()}';
    await keyStore.put(keyName, AtData()..data = jsonEncode(event.toJson()));

    AtData? stored = await keyStore.get(keyName);
    logger.warning('Created AtSignPKChangedEvent for $otherAtSign.'
        ' Stored event keyName: $keyName value: ${stored?.data}');

    // send a 'self' notification for clients which may be listening
    // expire it after 5 minutes since interested clients will be fetching
    // these events when they start up, as well as listening for notifications
    final notif = (AtNotificationBuilder()
          ..notification = keyName
          ..fromAtSign = atSign
          ..toAtSign = atSign
          ..ttl = 5 * 60 * 1000 // 5 minutes expiration
          ..type = NotificationType.self
          ..opType = OperationType.update
          ..atValue = jsonEncode(event.toJson()))
        .build();
    await notificationManager.notify(notif);
    logger
        .warning('Sent self notification re $otherAtSign AtSignPKChangedEvent.'
            ' Notif ID: ${notif.id}'
            ' Notification: ${notif.toJson()}');

    // Housekeeping for older clients.
    // Housekeeping (1): find shared_key.otherAtSign@myAtSign and rename it to
    // shared_key.other.until.now@myAtSign e.g. find shared_key.bob@alice and
    // rename it to shared_key.bob.until.<epochMillis>@alice
    int now = DateTime.now().millisecondsSinceEpoch;
    var nameOfMyCopyOfSharedKey =
        'shared_key.${otherAtSign.withoutAt()}$atSign';
    if (await keyStore.exists(nameOfMyCopyOfSharedKey)) {
      AtData data = (await keyStore.get(nameOfMyCopyOfSharedKey))!;

      logger.warning('Removing $nameOfMyCopyOfSharedKey');
      await keyStore.remove(nameOfMyCopyOfSharedKey);

      var copyOfSharedKeyKeyName =
          'shared_key.${otherAtSign.withoutAt()}.until.$now$atSign';
      logger.warning('Creating $copyOfSharedKeyKeyName');
      await keyStore.put(copyOfSharedKeyKeyName, data);
    }

    // Housekeeping (2): update the cache
    // and ensure that ttr is set to -1 (cache indefinitely)
    await keyStore.remove(cachedKeyName);
    atData.metaData!.ttr = -1;
    await keyStore.put(cachedKeyName, atData);
  }

  /// The origin's timestamps as carried on remotely-looked-up [metadata],
  /// asserted into the cached copy's write so the cache holds the origin's
  /// createdAt/updatedAt/expiresAt/availableAt rather than values rederived
  /// on this server's clock at cache time. Null when the remote record
  /// carries none (the builder then stamps as it always has).
  ///
  /// Deliberately NOT used for `cached:public:publickey@` writes
  /// ([putCachedPublicKey]): that flow re-creates the cached entry on a
  /// public-key change precisely so its createdAt records when THIS server
  /// learned of the new key — the signal the PK-change handling is built
  /// on — and asserting the origin's createdAt would erase it.
  AtAssertedTimestamps? _assertedFromRemote(AtMetaData? metadata) {
    if (metadata == null ||
        (metadata.createdAt == null &&
            metadata.updatedAt == null &&
            metadata.expiresAt == null &&
            metadata.availableAt == null)) {
      return null;
    }
    // Derive the relative a remote absolute implies only when the remote
    // record carries NONE of it. A 0 here is the origin's own value, never
    // a coercion artefact: this path parses the remote record with
    // AtMetaData.fromJson, which preserves a null ttl/ttb, unlike commons
    // Metadata.fromJson on the update:json verb path, which turns an absent
    // one into 0. So a `ttb: 0` ("available with no delay") is cached as it
    // stands rather than replaced by the gap between the record's
    // updatedAt and its availableAt — which is not that record's ttb
    // whenever the two were stamped from different clocks, as they are for
    // a record reaching the cache with a ttb but no availableAt of its own
    // (setTTB then stamps one here, from this server's clock, while
    // updatedAt stays the origin's).
    return AtAssertedTimestamps(
        createdAt: metadata.createdAt,
        updatedAt: metadata.updatedAt,
        expiresAt: metadata.expiresAt,
        availableAt: metadata.availableAt,
        deriveTtl: metadata.expiresAt != null && metadata.ttl == null,
        deriveTtb: metadata.availableAt != null && metadata.ttb == null);
  }

  /// Does the remote lookup - returns the Atsign Protocol string which it receives
  Future<String?> _remoteLookUp(String key,
      {required bool handshakeRequired}) async {
    logger.info("_remoteLookup: $key");
    var index = key.indexOf('@');
    var otherAtSign = key.substring(index);
    OutboundClient outBoundClient = await outboundClientManager.getClient(
        otherAtSign, _dummyInboundConnection,
        handshakeRequired: handshakeRequired);

    return await outBoundClient.lookUp(key, handshake: handshakeRequired);
  }
}
