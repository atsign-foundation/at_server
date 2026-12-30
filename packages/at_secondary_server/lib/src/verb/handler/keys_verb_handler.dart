import 'dart:collection';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/enroll/enroll_datastore_value.dart';
import 'package:at_secondary/src/enroll/enrollment_manager.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';

/// Handles `keys:`, which answers only an enrollment's own two encryption
/// keys: `keys:get:keyName:<enrollmentId>.default_enc_private_key.__manage@<atSign>`
/// and `keys:get:keyName:<enrollmentId>.default_self_enc_key.__manage@<atSign>`,
/// on a connection authenticated as that enrollment.
///
/// A `keys:get` of any other key is refused with [UnAuthorizedException], and
/// any other form of `keys:` with [InvalidSyntaxException], before the store
/// is read or written. A request from a connection whose enrollment has no
/// record is refused with [UnAuthorizedException] before the key is read.
class KeysVerbHandler extends AbstractVerbHandler {
  static Keys keys = Keys();

  final EnrollmentManager enMgr;
  final Atsign atSign;
  KeysVerbHandler(super.keyStore, this.enMgr, this.atSign);

  @override
  CommandVerb get commandVerb => CommandVerb.keys;

  @override
  Verb getVerb() {
    return keys;
  }

  @override
  Future<void> processVerb(
    Response response,
    HashMap<String, String?> verbParams,
    InboundConnection atConnection,
  ) async {
    final connectionMetadata =
        atConnection.metaData as InboundConnectionMetadata;
    final String? enrollmentId = connectionMetadata.enrollmentId;
    if (enrollmentId == null) {
      throw AtEnrollmentException(
          'Keys verb cannot be accessed without an enrollmentId');
    }
    final String? keyName = _ownEncryptionKeyAskedFor(verbParams, enrollmentId);
    if (keyName == null) {
      throw UnAuthorizedException('keys: answers only keys:get:keyName: of '
          'enrollment $enrollmentId\'s own default_enc_private_key or '
          'default_self_enc_key');
    }

    final EnrollDataStoreValue enrollment;
    try {
      enrollment = await AtSecondaryServerImpl.getInstance()
          .enrollmentManager
          .getEnrollmentById(enrollmentId);
    } on KeyNotFoundException {
      throw UnAuthorizedException('keys: answers nothing for enrollment '
          '$enrollmentId, which has no record');
    }
    if (enrollment.approval?.state != EnrollmentStatus.approved.name) {
      throw AtEnrollmentException('Enrollment Id $enrollmentId is not '
          'approved. current state: ${enrollment.approval?.state}');
    }

    final AtData? value;
    try {
      value = await keyStore.get(keyName);
    } on KeyNotFoundException {
      throw KeyNotFoundException('key $keyName not found in keystore');
    }
    response.data = value?.data;
  }

  /// The stored name of the key [verbParams] asks for when it is
  /// [enrollmentId]'s own encryption private key or self encryption key; null
  /// for any other key.
  String? _ownEncryptionKeyAskedFor(
      HashMap<String, String?> verbParams, String enrollmentId) {
    final String folded = canonicalAtKey(verbParams[AtConstants.keyName]!);
    for (final String own in [
      enMgr.keyForPEK(enrollmentId),
      enMgr.keyForSEK(enrollmentId),
    ]) {
      if (folded == own) return own;
    }
    return null;
  }
}
