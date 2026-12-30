import 'dart:collection';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/constants/wire_param_names.dart';
import 'package:at_secondary/src/notification/notification_manager_impl.dart';
import 'package:at_secondary/src/notification/reserved_namespace.dart';
import 'package:at_secondary/src/server/at_secondary_config.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/utils/logging_util.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:at_secondary/src/verb/handler/change_verb_handler.dart';
import 'package:at_secondary/src/verb/verb_enum.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';

class DeleteVerbHandler extends ChangeVerbHandler {
  static Delete delete = Delete();
  static bool _autoNotify = AtSecondaryConfig.autoNotify;
  Set<String>? protectedKeys;

  final NotificationManager notificationManager;

  DeleteVerbHandler(
    super.keyStore,
    super.statsNotificationService,
    this.notificationManager,
  );

  static setAutoNotify(bool newState) {
    _autoNotify = newState;
  }

  @override
  bool accept(String command) =>
      command.startsWith('${getName(VerbEnum.delete)}:');

  @override
  Verb getVerb() {
    return delete;
  }

  @override
  HashMap<String, String?> parse(String command) {
    var verbParams = super.parse(command);
    if (command.contains('public:')) {
      verbParams.putIfAbsent('isPublic', () => 'true');
    }
    if (command.contains('cached:')) {
      verbParams.putIfAbsent('isCached', () => 'true');
    }
    return verbParams;
  }

  @override
  Future<void> processVerb(
      Response response,
      HashMap<String, String?> verbParams,
      InboundConnection atConnection) async {
    String atSign = '';
    if (verbParams[AtConstants.atSign] != null) {
      atSign = verbParams[AtConstants.atSign]!.toAtsign();
    }
    // NOTE :dAt is the caller-asserted deletion time; with :nc there is no
    // commit entry for it to stamp.
    DateTime? deletedAt;
    if (verbParams[WireParams.deletedAt] != null) {
      deletedAt = DateTime.parse(verbParams[WireParams.deletedAt]!);
    }
    var deleteKey = verbParams[AtConstants.atKey];
    if (verbParams[AtConstants.atKey] != AtConstants.atCramSecret) {
      deleteKey = '$deleteKey$atSign';
    }
    protectedKeys ??= _getProtectedKeys();
    final canonicalKey = canonicalAtKey(deleteKey!);
    if (_isProtectedKey(canonicalKey, isCached: verbParams['isCached'])) {
      throw UnAuthorizedException(
          'Cannot delete protected key: \'$canonicalKey\'');
    }
    if (verbParams[AtConstants.forAtSign] != null) {
      deleteKey = '${verbParams[AtConstants.forAtSign]!.toAtsign()}:$deleteKey';
    }
    if (verbParams['isPublic'] == 'true') {
      deleteKey = 'public:$deleteKey';
    }
    if (verbParams['isCached'] == 'true') {
      deleteKey = 'cached:$deleteKey';
    }
    assert(deleteKey.isNotEmpty);
    final String typedKey = deleteKey;

    await notificationManager.recordLocks.protect(
        typedKey,
        () => _deleteRecord(
            response, verbParams, atConnection, typedKey, deletedAt));
  }

  /// Checks that [atConnection] may delete the record [typedKey], removes it,
  /// and notifies the atSign it was shared with.
  Future<void> _deleteRecord(
      Response response,
      HashMap<String, String?> verbParams,
      InboundConnection atConnection,
      String typedKey,
      DateTime? deletedAt) async {
    await super.processVerb(response, verbParams, atConnection);
    // NOTE the keystore's own fold, not a copy of it: the checks below decide
    // by string equality against this value.
    final String keyToDelete = canonicalAtKey(typedKey);
    InboundConnectionMetadata inboundConnectionMetadata =
        atConnection.metaData as InboundConnectionMetadata;

    bool isAuthorized =
        await super.isAuthorized(inboundConnectionMetadata, atKey: keyToDelete);

    if (!isAuthorized) {
      throw UnAuthorizedException(
          'Connection with enrollment ID ${inboundConnectionMetadata.enrollmentId}'
          ' is not authorized to delete key: $keyToDelete');
    }
    // NOTE a reserved namespace's records change only through the verbs that
    // own it.
    final String? reserved = reservedNamespaceBarringChange(keyToDelete,
        atSign: AtSecondaryServerImpl.getInstance().currentAtSign,
        enrollmentId: inboundConnectionMetadata.enrollmentId);
    if (reserved != null) {
      throw UnAuthorizedException('Record in reserved namespace'
          ' ${sanitiseForLogging(reserved)} may not be deleted');
    }
    bool cramSecretExisted = false;
    try {
      await AtSecondaryServerImpl.getInstance()
          .enrollmentManager
          .serialiseIfApsk(keyToDelete, () async {
        // NOTE cached data is exempt: another atSign's cached copy may always
        // be deleted.
        if (verbParams['isCached'] != 'true') {
          if (await keyStore.exists(keyToDelete)) {
            AtData atData = (await keyStore.get(keyToDelete))!;
            if (atData.metaData?.immutable == true) {
              bool force = verbParams[AtConstants.force] == AtConstants.force;
              if (!force) {
                throw IllegalStateException('Immutable records may not be'
                    ' deleted without the force flag');
              }
            }
          }
        }
        // NOTE read immediately before the removal: removing a key the store
        // does not hold is not an error here.
        cramSecretExisted = keyToDelete == AtConstants.atCramSecret &&
            await keyStore.exists(keyToDelete);
        var result = await keyStore.remove(keyToDelete,
            skipCommit: verbParams[WireParams.noCommit] != null,
            deletedAt: deletedAt);
        response.data = result?.toString();
        logger.finer('delete success. delete key: $keyToDelete');
      });
    } on KeyNotFoundException {
      logger.warning('key $keyToDelete does not exist in keystore');
      rethrow;
    }

    // NOTE the marker stops the CRAM secret being replanted on a later start,
    // and is written only after the removal has actually succeeded. It is
    // deliberately outside the try above: one guard per operation.
    if (cramSecretExisted) {
      await keyStore.put(
          AtConstants.atCramSecretDeleted, AtData()..data = 'true');
    }

    try {
      if (!keyToDelete.startsWith('@')) {
        return;
      }
      var forAtSign = verbParams[AtConstants.forAtSign];
      var key = verbParams[AtConstants.atKey];
      var atSign = verbParams[AtConstants.atSign];
      if (forAtSign.isNotNullOrEmpty) {
        forAtSign = forAtSign!.toAtsign();
      }
      if (atSign.isNotNullOrEmpty) {
        atSign = atSign!.toAtsign();
      }

      if (_autoNotify && (forAtSign != atSign)) {
        try {
          await _notify(
              forAtSign,
              atSign,
              key,
              SecondaryUtil.getNotificationPriority(
                  verbParams[AtConstants.priority]),
              deletedAt: deletedAt);
        } catch (exception) {
          logger.severe(
              'Exception while sending notification ${exception.toString()}');
        }
      }
    } catch (exception) {
      logger.severe(
          'Exception while sending notification ${exception.toString()}');
    }
  }

  Future<void> _notify(forAtSign, atSign, key, priority,
      {DateTime? deletedAt}) async {
    if (forAtSign == null) {
      return;
    }
    key = '$forAtSign:$key$atSign';
    // NOTE a client-asserted :dAt travels as the metadata's updatedAt, and
    // without an assertion no metadata is attached at all.
    var atNotification = (AtNotificationBuilder()
          ..type = NotificationType.sent
          ..fromAtSign = atSign
          ..toAtSign = forAtSign
          ..notification = key
          ..priority = priority
          ..opType = OperationType.delete
          ..atMetaData = deletedAt == null
              ? null
              : (AtMetaData()
                ..updatedAt = deletedAt.toUtcMillisecondsPrecision()))
        .build();
    await notificationManager.notify(atNotification);
  }

  /// The atServer's own protected keys, folded as the keystore folds keys.
  Set<String> _getProtectedKeys() {
    final atSign = AtSecondaryServerImpl.getInstance().currentAtSign;
    return {
      for (final key in AtSecondaryConfig.protectedKeys)
        canonicalAtKey(key.replaceFirst('<@atsign>', atSign))
    };
  }

  bool _isProtectedKey(String key, {String? isCached}) {
    isCached ??= 'false';
    if (protectedKeys!.contains(key) && isCached == 'false') {
      logger.severe('Cannot delete key. \'$key\' is a protected key');
      return true;
    }
    return false;
  }
}
