import 'dart:collection';
import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/caching/cache_manager.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/constants/wire_param_names.dart';
import 'package:at_secondary/src/enroll/enroll_datastore_value.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client_manager.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';
import 'package:logging/logging.dart';
import 'package:meta/meta.dart';

/// Handles `scan`, which returns the keys this connection may look up.
class ScanVerbHandler extends AbstractVerbHandler {
  static Scan scan = Scan();
  final OutboundClientManager outboundClientManager;
  final AtCacheManager cacheManager;

  ScanVerbHandler(
      super.keyStore, this.outboundClientManager, this.cacheManager);

  @override
  CommandVerb get commandVerb => CommandVerb.scan;

  @override
  Verb getVerb() {
    return scan;
  }

  /// Throws [UnAuthenticatedException] when a scan names another atSign, or
  /// asks for the commit log, on an unauthenticated connection.
  @override
  Future<void> processVerb(
      Response response,
      HashMap<String, String?> verbParams,
      InboundConnection atConnection) async {
    var atConnectionMetadata =
        atConnection.metaData as InboundConnectionMetadata;
    final Atsign? forAtSign = verbParams[AtConstants.forAtSign]?.toAtsign();
    var scanRegex = verbParams[AtConstants.regex];
    var showHiddenKeys =
        verbParams[AtConstants.showHidden] == 'true' ? true : false;

    try {
      var currentAtSign = AtSecondaryServerImpl.getInstance().currentAtSign;
      if (verbParams[WireParams.commitLog] != null) {
        if (!atConnectionMetadata.isAuthenticated) {
          throw UnAuthenticatedException(
              'scan:cl requires an authenticated connection');
        }
        if ((forAtSign != null && forAtSign.isNotEmpty) &&
            forAtSign != currentAtSign) {
          // NOTE the outbound scan proxy cannot forward :cl, so a remote
          // commit-log scan is refused rather than silently degraded.
          throw InvalidRequestException(
              'scan:cl can only scan this atSign\'s own commit log');
        }
        response.data = jsonEncode(await getCommitLogEntries(
            atConnectionMetadata, scanRegex, showHiddenKeys, currentAtSign));
        return;
      }
      if ((forAtSign != null && forAtSign.isNotEmpty) &&
          forAtSign != currentAtSign) {
        if (!atConnectionMetadata.isAuthenticated) {
          throw UnAuthenticatedException(
              'Scan to another atSign cannot be performed without auth');
        }
        response.data = jsonEncode(await _getExternalKeys(
            forAtSign, scanRegex, atConnection, currentAtSign));
      } else {
        response.data = jsonEncode(await getLocalKeys(
            atConnectionMetadata, scanRegex, showHiddenKeys, currentAtSign));
      }
    } on Exception catch (e) {
      response.isError = true;
      response.errorMessage = e.toString();
      rethrow;
    }
  }

  /// The names of the keys [forAtSign] shares with [currentAtSign], matching
  /// [scanRegex], that [atConnection] is authorised to look up. Throws
  /// [AtConnectException] when the answer is not a list of names.
  Future<List<String>> _getExternalKeys(String forAtSign, String? scanRegex,
      InboundConnection atConnection, String currentAtSign) async {
    final OutboundClient outBoundClient = await outboundClientManager
        .getClient(forAtSign, atConnection, handshakeRequired: true);
    var handShake = false;
    if (!outBoundClient.isHandShakeDone) {
      await outBoundClient.connect();
      handShake = true;
    }
    final String? answer =
        await outBoundClient.scan(handshake: handShake, regex: scanRegex);
    final List<String>? names = _namesIn(answer!);
    if (names == null) {
      throw AtConnectException("$forAtSign's atServer answered a scan with "
          'something other than a list of names');
    }

    final md = atConnection.metaData as InboundConnectionMetadata;
    final bool cram = AbstractVerbHandler.isCramConnection(md);
    final String? enrollmentId = md.enrollmentId;
    // NOTE read after the answer has arrived, so the grants are those held now.
    final EnrollDataStoreValue? enrollment = cram || enrollmentId == null
        ? null
        : await resolveEnrollment(enrollmentId);
    return names
        .where((name) => isAuthorizedSync(enrollment, enrollmentId,
            cram: cram, atKey: '$currentAtSign:$name'))
        .toList();
  }

  /// The names in [answer], a `data:` line, or null when it holds anything
  /// other than a JSON list of strings.
  List<String>? _namesIn(String answer) {
    final Object? decoded;
    try {
      decoded = jsonDecode(answer.replaceFirst('data:', ''));
    } on FormatException {
      return null;
    }
    return decoded is List && decoded.every((name) => name is String)
        ? decoded.cast<String>()
        : null;
  }

  @visibleForTesting
  Future<List<String>> getLocalKeys(
      InboundConnectionMetadata atConnectionMetadata,
      String? scanRegex,
      bool showHiddenKeys,
      String currentAtSign) async {
    List<String> localKeysList =
        await (await keyStore.getKeys(regex: scanRegex)).toList();
    if (logger.logger.isLoggable(Level.INFO)) {
      logger.info('${localKeysList.length} local keys for regex $scanRegex');
    } else if (logger.logger.isLoggable(Level.FINER)) {
      logger.finer('${localKeysList.length} local keys for regex $scanRegex'
          ' : $localKeysList');
    }
    if (atConnectionMetadata.isAuthenticated) {
      localKeysList
          .removeWhere((key) => _isPrivateKeyForAtSign(key, showHiddenKeys));
      if (AbstractVerbHandler.isCramConnection(atConnectionMetadata)) {
        return localKeysList;
      }
      if (atConnectionMetadata.enrollmentId == null ||
          atConnectionMetadata.enrollmentId!.isEmpty) {
        return <String>[];
      }
      return await _filterKeysBasedOnEnrollmentId(
          atConnectionMetadata, localKeysList, currentAtSign);
    } else if (atConnectionMetadata.isPolAuthenticated) {
      // TODO: Refactor along with atKey and Scan refactoring.
      localKeysList.removeWhere((key) =>
          key.toString().startsWith('${atConnectionMetadata.fromAtSign}:') ==
              false ||
          key.toString().startsWith('public:_'));
      for (int i = 0; i < localKeysList.length; i++) {
        localKeysList[i] = localKeysList[i]
            .replaceAll('${atConnectionMetadata.fromAtSign}:', '');
      }
      return localKeysList;
    } else {
      localKeysList.removeWhere((key) =>
          key.startsWith('public:_') || key.startsWith('public:') == false);
      for (int i = 0; i < localKeysList.length; i++) {
        localKeysList[i] = localKeysList[i].replaceAll('public:', '');
      }
      return localKeysList;
    }
  }

  /// The commit-log entries visible to this connection, as the JSON-ready
  /// maps `scan:cl` returns, in ascending commitId order:
  /// `{"atKey", "operation" (the CommitOp symbol sync also uses), "commitId",
  /// "opTime" (ISO 8601 UTC)}`. The same filters as a keystore scan apply,
  /// and DELETE entries are included.
  @visibleForTesting
  Future<List<Map<String, Object?>>> getCommitLogEntries(
      InboundConnectionMetadata atConnectionMetadata,
      String? scanRegex,
      bool showHiddenKeys,
      String currentAtSign) async {
    final commitLog = keyStore.commitLog;
    if (commitLog == null) {
      return [];
    }
    final regex = scanRegex == null ? null : RegExp(scanRegex);
    final byKey = <String, CommitEntry>{};
    await for (final entry in commitLog.iterate()) {
      final atKey = entry.atKey;
      if (atKey == null || entry.commitId == null) {
        continue;
      }
      if (_isPrivateKeyForAtSign(atKey, showHiddenKeys)) {
        continue;
      }
      if (regex != null && !regex.hasMatch(atKey)) {
        continue;
      }
      byKey[atKey] = entry;
    }
    List<String> visibleKeys = byKey.keys.toList();
    if (!AbstractVerbHandler.isCramConnection(atConnectionMetadata)) {
      if (atConnectionMetadata.enrollmentId == null ||
          atConnectionMetadata.enrollmentId!.isEmpty) {
        visibleKeys = <String>[];
      } else {
        visibleKeys = await _filterKeysBasedOnEnrollmentId(
            atConnectionMetadata, visibleKeys, currentAtSign);
      }
    }
    final entries = visibleKeys.map((key) => byKey[key]!).toList()
      ..sort((a, b) => a.commitId!.compareTo(b.commitId!));
    return entries
        .map((entry) => <String, Object?>{
              'atKey': entry.atKey,
              'operation': entry.operation.name,
              'commitId': entry.commitId,
              'opTime': entry.opTime == null
                  ? null
                  : VerbUtil.formatIso8601Micros(entry.opTime!),
            })
        .toList();
  }

  /// Whether [key] is hidden from a scan: a `private:`, `privatekey:`,
  /// `local:`, `public:_` or `_` key. [showHiddenKeys] re-admits the last two.
  bool _isPrivateKeyForAtSign(String key, bool showHiddenKeys) {
    if ((key.startsWith('public:__') || key.startsWith('_')) &&
        showHiddenKeys) {
      return false;
    }
    return key.startsWith('private:') ||
        key.startsWith('privatekey:') ||
        key.startsWith('local:') ||
        key.startsWith('public:_') ||
        key.startsWith('_');
  }

  /// [localKeysList] narrowed to what the connection's enrollment may read:
  /// the public keys, plus the keys whose namespace it is authorised for.
  Future<List<String>> _filterKeysBasedOnEnrollmentId(
      InboundConnectionMetadata atConnectionMetadata,
      List<String> localKeysList,
      String currentAtSign) async {
    EnrollDataStoreValue enrollment = await AtSecondaryServerImpl.getInstance()
        .enrollmentManager
        .getEnrollmentById(atConnectionMetadata.enrollmentId!);
    var enrollNamespaces = enrollment.namespaces;

    if (enrollNamespaces.isEmpty) {
      logger.finer(
          'For the enrollmentId ${atConnectionMetadata.enrollmentId} no namespaces are enrolled. Returning empty list');
      return [];
    }

    // NOTE ahead of the '*' fast path below, which never calls isAuthorized:
    // an enrollment that has left approved sees only the public keys.
    if (enrollment.approval?.state != EnrollmentStatus.approved.name) {
      logger.warning(
          'Enrollment ${atConnectionMetadata.enrollmentId} is not approved'
          ' (${enrollment.approval?.state}); scan returns public keys only');
      localKeysList.removeWhere((key) => !key.startsWith('public:'));
      return localKeysList;
    }

    // NOTE this fast path skips the per-key branch below, so it must exclude
    // __manage and other enrollments' reserved namespaces itself.
    if (enrollNamespaces.containsKey(EnrollmentConstants.allNamespaces)) {
      localKeysList.removeWhere((key) =>
          !key.startsWith('public:') &&
          (AbstractVerbHandler.isEnrollManageKey(key) ||
              AbstractVerbHandler.isForeignPerEnrollmentReservedKey(
                  key, atConnectionMetadata.enrollmentId)));
      return localKeysList;
    }

    // NOTE removing a key shortens the list, so "index" advances only when
    // the key is retained.
    int index = 0;
    while (index < localKeysList.length) {
      String key = localKeysList[index];
      if (key.startsWith('public:')) {
        index++;
        continue;
      }
      if (!key.contains('.')) {
        localKeysList.remove(key);
        continue;
      }

      bool mayRead = await super.isAuthorized(atConnectionMetadata, atKey: key);
      if (!mayRead) {
        localKeysList.remove(key);
        continue;
      }
      index++;
    }
    return localKeysList;
  }
}
