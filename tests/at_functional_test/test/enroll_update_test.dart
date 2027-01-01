import 'dart:convert';
import 'dart:typed_data';

import 'package:at_chops/at_chops.dart';
import 'package:at_demo_data/at_demo_data.dart';
import 'package:at_functional_test/conf/config_util.dart';
import 'package:at_functional_test/connection/outbound_connection_wrapper.dart';
import 'package:at_functional_test/utils/apkam_keys.dart';
import 'package:at_functional_test/utils/auth_utils.dart';
import 'package:at_functional_test/utils/encryption_util.dart';
import 'package:at_functional_test/utils/ml_dsa_login.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

/// Functional coverage of `enroll:update` — an approved enrollment amending
/// its own record, and in particular rotating its APKAM authentication
/// keypair while keeping its enrollment id.
///
/// The unit suite in `at_secondary_server` pins the handler's decisions
/// directly. What only the wire can show is the thing the whole operation
/// exists for: after a rotation the NEW key authenticates and the OLD one
/// does not. A unit test can assert the record changed; it cannot assert that
/// PKAM now judges a different key.
void main() {
  String atSign = ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignName'];
  String host = ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignUrl'];
  int port = ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignPort'];

  String encryptedPrivateKey = EncryptionUtil.encryptValue(
      encryptionPrivateKeyMap[atSign]!, apkamSymmetricKeyMap[atSign]!);
  String encryptedSelfKey = EncryptionUtil.encryptValue(
      aesKeyMap[atSign]!, apkamSymmetricKeyMap[atSign]!);
  String encryptedApkamSymmetricKey = EncryptionUtil.encryptKey(
      apkamSymmetricKeyMap[atSign]!, encryptionPublicKeyMap[atSign]!);

  List<OutboundConnectionFactory> open = [];

  /// The keypair each enrollment this file creates was created with, by
  /// enrollment id.
  Map<String, ApkamKeys> keysOf = {};

  String privateKeyOf(String enrollmentId) => keysOf[enrollmentId]!.privateKey;

  Future<OutboundConnectionFactory> newConnection() async {
    OutboundConnectionFactory c = await OutboundConnectionFactory()
        .initiateConnectionWithListener(atSign, host, port);
    open.add(c);
    return c;
  }

  Future<OutboundConnectionFactory> ownerConnection() async {
    OutboundConnectionFactory c = await newConnection();
    expect((await c.authenticateConnection(authType: AuthType.cram)).trim(),
        'data:success');
    return c;
  }

  /// An approved enrollment holding [namespaces], via the ordinary OTP flow.
  ///
  /// Run-unique app/device names: an approved `(appName, deviceName)` pair
  /// cannot be re-used, so fixed names pass once and collide on the next run
  /// against the same virtualenv.
  ///
  /// Its client authentication signing key is an RSA one recorded in
  /// [keysOf], or the ML-DSA-65 [mlDsaPublicKey] when given.
  Future<String> createApprovedEnrollment(OutboundConnectionFactory owner,
      {required Map<String, String> namespaces,
      Uint8List? mlDsaPublicKey}) async {
    String otp = (await owner.sendRequestToServer('otp:get'))
        .replaceFirst('data:', '')
        .trim();
    String appName = 'upd-app-${Uuid().v4().hashCode}';
    String deviceName = 'upd-dev-${Uuid().v4().hashCode}';
    // One enroll:request per connection: the rate limiter is per-connection.
    OutboundConnectionFactory requester = await newConnection();
    ApkamKeys? keys = mlDsaPublicKey == null ? mintApkamKeys() : null;
    String keyFields = keys == null
        ? '"apkamPublicKey":"${base64Encode(mlDsaPublicKey!)}",'
            '"signingAlgo":"mldsa65"'
        : '"apkamPublicKey":"${keys.publicKey}"';
    String response = await requester.sendRequestToServer(
        'enroll:request:{"appName":"$appName","deviceName":"$deviceName","namespaces":${jsonEncode(namespaces)},"otp":"$otp",$keyFields,"encryptedAPKAMSymmetricKey":"$encryptedApkamSymmetricKey"}');
    String enrollmentId =
        jsonDecode(response.replaceFirst('data:', ''))['enrollmentId'];
    if (keys != null) keysOf[enrollmentId] = keys;
    String approval = await owner.sendRequestToServer(
        'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"$encryptedPrivateKey","encryptedDefaultSelfEncryptionKey":"$encryptedSelfKey"}');
    expect(jsonDecode(approval.replaceFirst('data:', ''))['status'], 'approved');
    return enrollmentId;
  }

  /// The proof-of-possession a rotation must carry: a signature by the NEW
  /// private key over `<enrollmentId>|<apkamPublicKey>|<signingAlgo>`.
  ///
  /// `AtSigningMode.pkam` rather than `data` — `data` signs with the
  /// encryption keypair, so it cannot express possession of a signing key.
  String popSignature(AtPkamKeyPair pair, String enId, String algo) {
    final input = AtSigningInput('$enId|${pair.atPublicKey.publicKey}|$algo')
      ..signingAlgoType = SigningAlgoType.rsa2048
      ..hashingAlgoType = HashingAlgoType.sha256
      ..signingMode = AtSigningMode.pkam;
    return AtChopsImpl(AtChopsKeys.create(null, pair)).sign(input).result;
  }

  /// Whether [privateKey] can PKAM-authenticate as [enrollmentId] right now.
  ///
  /// Its own fresh connection each time, because a failed authentication is
  /// not something a connection is expected to survive.
  ///
  /// The challenge handling mirrors `_apkamAuthentication` in
  /// outbound_connection_wrapper.dart EXACTLY — same clientConfig, and
  /// `replaceAll('data:', '')` and nothing more. Trimming it or stripping the
  /// `@<atSign>@` prompt changes the bytes the digest covers, and the only
  /// symptom is an authentication that fails for a reason having nothing to
  /// do with the key. This helper exists at all because a refused
  /// authentication has to come back as `false`, whether the server answered
  /// with an error or closed the socket, and half the point here is asking
  /// the question of a key that was rotated OUT.
  Future<bool> canAuthenticate(String enrollmentId, String privateKey) async {
    OutboundConnectionFactory c = await newConnection();
    String fromResponse = await c.sendRequestToServer(
        'from:$atSign:clientConfig:${jsonEncode({'version': '3.0.57'})}');
    String signature = AuthenticationUtils.generatePKAMDigest(
        privateKey, fromResponse.replaceAll('data:', ''));
    try {
      String r = await c
          .sendRequestToServer('pkam:enrollmentId:$enrollmentId:$signature');
      return r.trim() == 'data:success';
    } on Exception {
      return false;
    }
  }

  tearDown(() async {
    for (final c in open) {
      c.close();
    }
    open.clear();
  });

  group('enroll:update', () {
    test('a rotation moves authentication to the new key and off the old one',
        () async {
      final owner = await ownerConnection();
      final enId =
          await createApprovedEnrollment(owner, namespaces: {'buzz': 'rw'});

      expect(await canAuthenticate(enId, privateKeyOf(enId)), true,
          reason: 'the enrollment must authenticate before the rotation, or '
              'the after-check proves nothing');

      final newPair = AtChopsUtil.generateAtPkamKeyPair();
      final newPub = newPair.atPublicKey.publicKey;

      final self = await newConnection();
      expect(
          (await self.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: enId,
                  privateKey: privateKeyOf(enId)))
              .trim(),
          'data:success');

      final response = await self.sendRequestToServer(
          'enroll:update:{"enrollmentId":"$enId","apkamPublicKey":"$newPub",'
          '"signingAlgo":"rsa2048","apkamPublicKeySignature":'
          '"${popSignature(newPair, enId, 'rsa2048')}"}');
      expect(jsonDecode(response.replaceFirst('data:', ''))['status'],
          'approved');

      // The point of the whole operation, and the part no unit test reaches.
      expect(
          await canAuthenticate(enId, newPair.atPrivateKey.privateKey), true,
          reason: 'the rotated-in key must authenticate as the SAME '
              'enrollment id');
      expect(await canAuthenticate(enId, privateKeyOf(enId)), false,
          reason: 'the rotated-out key must stop authenticating');
    });

    test('a rotation with an invalid proof is refused and changes nothing',
        () async {
      final owner = await ownerConnection();
      final enId =
          await createApprovedEnrollment(owner, namespaces: {'buzz': 'rw'});

      final newPair = AtChopsUtil.generateAtPkamKeyPair();
      final wrongPair = AtChopsUtil.generateAtPkamKeyPair();

      final self = await newConnection();
      expect(
          (await self.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: enId,
                  privateKey: privateKeyOf(enId)))
              .trim(),
          'data:success');

      // Signed by a key OTHER than the one being installed.
      final response = await self.sendRequestToServer(
          'enroll:update:{"enrollmentId":"$enId",'
          '"apkamPublicKey":"${newPair.atPublicKey.publicKey}",'
          '"signingAlgo":"rsa2048","apkamPublicKeySignature":'
          '"${popSignature(wrongPair, enId, 'rsa2048')}"}');
      expect(response.trim(), startsWith('error:'),
          reason: 'a proof that does not verify against the key being '
              'installed must be refused');

      // The differential half: the refusal left the record alone.
      expect(await canAuthenticate(enId, privateKeyOf(enId)), true,
          reason: 'the original key must still authenticate after a refused '
              'rotation');
      expect(
          await canAuthenticate(enId, newPair.atPrivateKey.privateKey), false,
          reason: 'the refused key must not have been installed');
    });

    /// Scenario: features/enrollment/update_authentication_key.feature
    test('An enrollment may not move from a post-quantum key to a legacy one',
        () async {
      final owner = await ownerConnection();
      final held = await MlDsa65PureDartAlgo().generateKeyPair();
      final enId = await createApprovedEnrollment(owner,
          namespaces: {'buzz': 'rw'}, mlDsaPublicKey: held.publicKey);
      final self = await newConnection();
      expect(await authenticateWithMlDsa(self, enId, held.secretKey),
          'data:success');

      final newPair = AtChopsUtil.generateAtPkamKeyPair();
      final response = (await self.sendRequestToServer(
              'enroll:update:{"enrollmentId":"$enId",'
              '"apkamPublicKey":"${newPair.atPublicKey.publicKey}",'
              '"signingAlgo":"rsa2048","apkamPublicKeySignature":'
              '"${popSignature(newPair, enId, 'rsa2048')}"}'))
          .trim();

      expect(response, startsWith('error:'), reason: response);
      final Map error = jsonDecode(response.replaceFirst('error:', ''));
      expect(error['errorCode'], 'AT0022');
      expect(
          error['errorDescription'],
          contains('enroll:update cannot change a post-quantum apkamPublicKey '
              'to a legacy one'));
      expect(await self.sendRequestToServer('scan'), startsWith('data:'),
          reason: 'the connection stays open');
      expect(
          await authenticateWithMlDsa(
              await newConnection(), enId, held.secretKey),
          'data:success',
          reason: 'the ML-DSA-65 key still authenticates');
      expect(
          await canAuthenticate(enId, newPair.atPrivateKey.privateKey), false,
          reason: 'the RSA key was not installed');
    });

    test('one enrollment cannot update another', () async {
      final owner = await ownerConnection();
      final target =
          await createApprovedEnrollment(owner, namespaces: {'buzz': 'rw'});
      final other =
          await createApprovedEnrollment(owner, namespaces: {'buzz': 'rw'});

      final c = await newConnection();
      expect(
          (await c.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: other,
                  privateKey: privateKeyOf(other)))
              .trim(),
          'data:success');

      final response = await c.sendRequestToServer(
          'enroll:update:{"enrollmentId":"$target","metadata":{"x":"y"}}');
      expect(response.trim(), startsWith('error:'),
          reason: 'enroll:update is self-only');
    });

    test('an update carrying apsk republishes the record', () async {
      final owner = await ownerConnection();
      final enId =
          await createApprovedEnrollment(owner, namespaces: {'buzz': 'rw'});

      final apsk = {
        'v': 1,
        'keys': [
          {
            'kid': 'e74a2a6bebafcb3f',
            'use': 'sign',
            'alg': 'mldsa65',
            'pub': 'ZnVuY3Rpb25hbC10ZXN0LWtleQ==',
            'status': 'active'
          }
        ]
      };

      final self = await newConnection();
      expect(
          (await self.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: enId,
                  privateKey: privateKeyOf(enId)))
              .trim(),
          'data:success');
      final response = await self.sendRequestToServer(
          'enroll:update:{"enrollmentId":"$enId","apsk":${jsonEncode(apsk)}}');
      expect(jsonDecode(response.replaceFirst('data:', ''))['status'],
          'approved');

      // Read it back the way a verifier does, not out of the enrollment
      // record: the published key is what every signature check resolves.
      final published =
          await owner.sendRequestToServer('llookup:public:_apsk.$enId.a.__e$atSign');
      expect(jsonDecode(published.replaceFirst('data:', '').trim()), apsk);
    });

    test('an update carrying apskLegacy republishes the BARE form', () async {
      // The move an enrollment makes going the other way. Asserted on the
      // resolved bytes because that is what a deployed consumer
      // base64-decodes: a JSON-encoded string would fail its parse, and a
      // jsonDecode-based assertion would pass on either.
      const bare =
          'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAupdatedbarekey';

      final owner = await ownerConnection();
      final enId =
          await createApprovedEnrollment(owner, namespaces: {'buzz': 'rw'});

      final self = await newConnection();
      expect(
          (await self.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: enId,
                  privateKey: privateKeyOf(enId)))
              .trim(),
          'data:success');
      final response = await self.sendRequestToServer(
          'enroll:update:{"enrollmentId":"$enId","apskLegacy":${jsonEncode(bare)}}');
      expect(jsonDecode(response.replaceFirst('data:', ''))['status'],
          'approved');

      final resolved = (await owner
              .sendRequestToServer('llookup:public:_apsk.$enId.a.__e$atSign'))
          .trim()
          .replaceFirst('data:', '');
      expect(resolved, bare);
      expect(resolved, isNot(jsonEncode(bare)));
    });

    test('switching shapes republishes AND clears the shape it left', () async {
      // enroll:update is the operation that moves an enrollment across, so it
      // is the one that can leave a record holding both. Both halves are
      // observable: the bytes a verifier resolves, and the record enroll:list
      // returns.
      const bare = 'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAswitchedkey';
      final array = {
        'v': 1,
        'keys': [
          {'kid': 'k', 'use': 'sign', 'alg': 'mldsa65', 'pub': 'c3dpdGNo'}
        ]
      };

      final owner = await ownerConnection();
      final enId =
          await createApprovedEnrollment(owner, namespaces: {'buzz': 'rw'});

      final self = await newConnection();
      expect(
          (await self.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: enId,
                  privateKey: privateKeyOf(enId)))
              .trim(),
          'data:success');

      Future<String> resolved() async => (await owner
              .sendRequestToServer('llookup:public:_apsk.$enId.a.__e$atSign'))
          .trim()
          .replaceFirst('data:', '');

      Future<Map> record() async {
        final listed = jsonDecode(
            (await owner.sendRequestToServer('enroll:list'))
                .replaceFirst('data:', '')) as Map;
        return listed.entries
            .firstWhere((e) => (e.key as String).startsWith('$enId.'))
            .value as Map;
      }

      // bare, then array, then back — each direction has to clear the other,
      // and a one-way test would pass on a handler that only clears one of them.
      await self.sendRequestToServer(
          'enroll:update:{"enrollmentId":"$enId","apskLegacy":${jsonEncode(bare)}}');
      expect(await resolved(), bare);
      expect((await record())['apskLegacy'], bare);

      await self.sendRequestToServer(
          'enroll:update:{"enrollmentId":"$enId","apsk":${jsonEncode(array)}}');
      expect(jsonDecode(await resolved()), array);
      final afterArray = await record();
      expect(afterArray['apsk'], array);
      expect(afterArray.containsKey('apskLegacy'), false,
          reason: 'the shape it left must not linger on the record');

      await self.sendRequestToServer(
          'enroll:update:{"enrollmentId":"$enId","apskLegacy":${jsonEncode(bare)}}');
      expect(await resolved(), bare);
      final afterBare = await record();
      expect(afterBare['apskLegacy'], bare);
      expect(afterBare.containsKey('apsk'), false);
    });

    test('an update carrying BOTH shapes is refused', () async {
      final owner = await ownerConnection();
      final enId =
          await createApprovedEnrollment(owner, namespaces: {'buzz': 'rw'});

      final self = await newConnection();
      expect(
          (await self.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: enId,
                  privateKey: privateKeyOf(enId)))
              .trim(),
          'data:success');

      final response = await self.sendRequestToServer(
          'enroll:update:{"enrollmentId":"$enId","apsk":{"v":1,"keys":[]},'
          '"apskLegacy":"MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A"}');
      expect(response.trim(), startsWith('error:'));
      expect(response, contains('mutually exclusive'),
          reason: 'matched on the message: enroll:update has other refusals '
              'that are also errors, so a startsWith check alone could go '
              'green on the wrong one');
    });
  });
}
