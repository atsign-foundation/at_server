import 'dart:convert';
import 'dart:typed_data';

import 'package:at_chops/at_chops.dart';
import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/pkam_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:elliptic/elliptic.dart' as elliptic;
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'enrollment_test_utils.dart';
import 'test_utils.dart';

/// A real client authentication signing keypair.
class ClientAuthKey {
  /// The `signingAlgo` token that names this kind of key.
  final String algo;

  /// The public half, spelled as `apkamPublicKey` carries it.
  final String publicKey;

  final Future<String> Function(Uint8List message) _sign;

  ClientAuthKey._(this.algo, this.publicKey, this._sign);

  static Future<ClientAuthKey> rsa() async {
    final pair = await RsaSignatureAlgo.rsa2048().generateKeyPair();
    return ClientAuthKey._(
        'rsa2048',
        base64Encode(pair.publicKey),
        (m) async => base64Encode(await RsaSignatureAlgo.rsa2048()
            .signBytes(m, secretKey: pair.secretKey)));
  }

  static Future<ClientAuthKey> ecc() async {
    final privateKey = elliptic.getSecp256r1().generatePrivateKey();
    final algo = EccSigningAlgo()..privateKey = privateKey;
    return ClientAuthKey._('ecc_secp256r1', privateKey.publicKey.toHex(),
        (m) async => base64Encode(algo.sign(m)));
  }

  static Future<ClientAuthKey> mlDsa65() async {
    final pair = await MlDsa65PureDartAlgo().generateKeyPair();
    return ClientAuthKey._(
        'mldsa65',
        base64Encode(pair.publicKey),
        (m) async => base64Encode(await MlDsa65PureDartAlgo()
            .signBytes(m, secretKey: pair.secretKey)));
  }

  Future<String> sign(String message) => _sign(utf8.encode(message));
}

/// A client's connection, which closing marks closed.
class ClientConnection extends DummyInboundConnection {
  @override
  Future<void> close() async => metadata.isClosed = true;
}

/// The code and description of a refusal, as the client reads them.
typedef WireError = ({String code, String description});

/// Runs [command] through [handler] on [connection] and returns what is
/// written back, a thrown refusal answered by the atServer's own exception
/// handler.
Future<String> sendOver(AbstractVerbHandler handler, String command,
    DummyInboundConnection connection) async {
  connection.lastWrittenData = null;
  try {
    await handler.process(command, connection);
  } catch (e) {
    await GlobalExceptionHandler.getInstance()
        .handleThrown(e, atConnection: connection);
  }
  return connection.lastWrittenData!;
}

/// The JSON a successful [answer] carries.
Map<String, dynamic> dataIn(String answer) {
  expect(answer, startsWith('data:'), reason: answer);
  return jsonDecode(answer.substring('data:'.length).split('\n').first);
}

/// The refusal [answer] carries.
WireError errorIn(String answer) {
  expect(answer, startsWith('error:'), reason: answer);
  final Map m =
      jsonDecode(answer.substring('error:'.length).split('\n').first);
  return (code: m['errorCode'], description: m['errorDescription']);
}

/// An approved enrollment holding [namespaces] and [key], admitted by
/// primary over the OTP path. Its record's `signingAlgo` is [recordedAlgo],
/// absent when null.
Future<String> enrolledWith(ETU etu, ClientAuthKey key,
    {required String? recordedAlgo,
    String appName = 'wavi-app',
    Map<String, String> namespaces = const {'wavi': 'rw'},
    Duration? expiry}) async {
  final String id = await etu.createPendingEnrollment(
      appName: appName,
      deviceName: 'device',
      namespaces: namespaces,
      apkamKeysExpiryDuration: expiry,
      apkamPublicKey: key.publicKey,
      signingAlgo: recordedAlgo);
  inboundConnection.metaData.authType = AuthType.apkam;
  await etu.approveEnrollment(etu.primaryEnId, id);
  return id;
}

/// Sends `pkam:` naming [enrollmentId] on a new connection, signing a fresh
/// challenge with [key], and returns the connection and the answer.
Future<(ClientConnection, String)> logIn(
    String enrollmentId, ClientAuthKey key) async {
  final ClientConnection connection = ClientConnection();
  final String sessionId = Uuid().v4();
  final String challenge = Uuid().v4();
  await keyValueStore.put(
      'private:$sessionId$alice', AtData()..data = challenge);
  connection.metaData
    ..sessionID = sessionId
    ..clientVersion = '3.0.57';
  final String signature = await key.sign('$sessionId$alice:$challenge');
  final String answer = await sendOver(
      PkamVerbHandler(keyValueStore),
      'pkam:signingAlgo:${key.algo}:enrollmentId:$enrollmentId:$signature',
      connection);
  return (connection, answer);
}

/// A new connection authenticated as [enrollmentId] with [key].
Future<ClientConnection> connectionAs(
    String enrollmentId, ClientAuthKey key) async {
  final (connection, answer) = await logIn(enrollmentId, key);
  expect(answer, startsWith('data:success'), reason: answer);
  return connection;
}

/// `enroll:request` for a new enrollment holding [key], named
/// [signingAlgo], or the token for that kind of key when null. With an [otp]
/// it carries the symmetric key such a request must.
String requestCommand(ClientAuthKey key, {String? signingAlgo, String? otp}) {
  final EnrollParams params = EnrollParams()
    ..appName = 'rf-app'
    ..deviceName = 'rf-device'
    ..apkamPublicKey = key.publicKey
    ..signingAlgo = signingAlgo ?? key.algo
    ..otp = otp
    ..encryptedAPKAMSymmetricKey =
        otp == null ? null : 'encrypted apkam symmetric key';
  return 'enroll:request:${jsonEncode(params.toJson())}';
}

/// `enroll:update` giving [enrollmentId] the new [key], named [signingAlgo],
/// or the token for that kind of key when null, with a valid signature by it.
Future<String> updateCommand(String enrollmentId, ClientAuthKey key,
    {String? signingAlgo}) async {
  final String algo = signingAlgo ?? key.algo;
  final EnrollParams params = EnrollParams()
    ..enrollmentId = enrollmentId
    ..apkamPublicKey = key.publicKey
    ..signingAlgo = algo
    ..apkamPublicKeySignature =
        await key.sign('$enrollmentId|${key.publicKey}|$algo');
  return 'enroll:update:${jsonEncode(params.toJson())}';
}
