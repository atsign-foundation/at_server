import 'dart:convert';
import 'dart:typed_data';

import 'package:at_chops/at_chops.dart' show MlDsa65PureDartAlgo;
import 'package:at_demo_data/at_demo_data.dart';
import 'package:at_functional_test/conf/config_util.dart';
import 'package:at_functional_test/connection/outbound_connection_wrapper.dart';
import 'package:at_functional_test/utils/apkam_keys.dart';
import 'package:at_functional_test/utils/auth_utils.dart';
import 'package:at_functional_test/utils/encryption_util.dart';
import 'package:at_functional_test/utils/ml_dsa_login.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

/// Functional coverage of the APKAM self-enrollment branch: an
/// `enroll:request` arriving on an APKAM-authenticated connection auto-
/// approves a successor that REPLACES that connection's enrollment, carrying
/// exactly the grants its predecessor held — no more, and no less.
///
/// The unit suite in `at_secondary_server` pins the handler's decisions
/// directly. These tests drive the same decisions over the wire, which is the
/// only place the surrounding machinery — the enrollment record's ttl, the
/// published `_apsk`, and whether the successor can actually PKAM-authenticate —
/// is observable.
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

  /// Connections opened by a test, closed in tearDown.
  List<OutboundConnectionFactory> open = [];

  /// The keypair each enrollment created with an RSA key holds, by
  /// enrollment id, each its own.
  Map<String, ApkamKeys> keysOf = {};

  String privateKeyOf(String enrollmentId) => keysOf[enrollmentId]!.privateKey;

  /// The secret key each enrollment created with an ML-DSA-65 key holds, by
  /// enrollment id, each its own: every successor is one.
  Map<String, Uint8List> mlDsaSecretKeyOf = {};

  /// Authenticates [connection] as [enrollmentId], with the keypair that
  /// enrollment was created with, and returns the server's response.
  Future<String> authenticate(
      OutboundConnectionFactory connection, String enrollmentId) async {
    final Uint8List? mlDsaSecretKey = mlDsaSecretKeyOf[enrollmentId];
    if (mlDsaSecretKey != null) {
      return authenticateWithMlDsa(connection, enrollmentId, mlDsaSecretKey);
    }
    return (await connection.authenticateConnection(
            authType: AuthType.apkam,
            enrollmentId: enrollmentId,
            privateKey: privateKeyOf(enrollmentId)))
        .trim();
  }

  Future<OutboundConnectionFactory> newConnection() async {
    OutboundConnectionFactory c = await OutboundConnectionFactory()
        .initiateConnectionWithListener(atSign, host, port);
    open.add(c);
    return c;
  }

  /// A CRAM-authenticated connection: the atSign's own, used to issue OTPs,
  /// approve enrollments and read enrollment records back.
  Future<OutboundConnectionFactory> ownerConnection() async {
    OutboundConnectionFactory c = await newConnection();
    expect((await c.authenticateConnection(authType: AuthType.cram)).trim(),
        'data:success');
    return c;
  }

  /// Creates an APPROVED enrollment holding exactly [namespaces] via the
  /// ordinary OTP flow, and returns its enrollment id. This is the predecessor a
  /// self-enrollment runs under.
  ///
  /// [appName] and [deviceName] default to run-unique values: an approved
  /// (appName, deviceName) pair may not be re-used by the ordinary path, so
  /// fixed names would pass once and collide on the next run.
  ///
  /// Its client authentication signing key is RSA, with no algorithm on the
  /// record, or ML-DSA-65 when [postQuantum].
  Future<String> createApprovedEnrollment(OutboundConnectionFactory owner,
      {required Map<String, String> namespaces,
      bool postQuantum = false,
      String? appName,
      String? deviceName,
      int? apkamKeysExpiryInMillis}) async {
    String otp = (await owner.sendRequestToServer('otp:get'))
        .replaceFirst('data:', '')
        .trim();
    appName ??= 'app-${Uuid().v4().hashCode}';
    deviceName ??= 'device-${Uuid().v4().hashCode}';
    String expiry = apkamKeysExpiryInMillis == null
        ? ''
        : ',"apkamKeysExpiryInMillis":$apkamKeysExpiryInMillis';
    // One enroll:request per connection: the rate limiter is per-connection,
    // and another test file lowers maxRequestsPerTimeFrame server-wide.
    OutboundConnectionFactory requester = await newConnection();
    final String keyFields;
    final void Function(String enrollmentId) recordKeys;
    if (postQuantum) {
      final mlDsa = await MlDsa65PureDartAlgo().generateKeyPair();
      keyFields = '"apkamPublicKey":"${base64Encode(mlDsa.publicKey)}",'
          '"signingAlgo":"mldsa65"';
      recordKeys = (id) => mlDsaSecretKeyOf[id] = mlDsa.secretKey;
    } else {
      ApkamKeys keys = mintApkamKeys();
      keyFields = '"apkamPublicKey":"${keys.publicKey}"';
      recordKeys = (id) => keysOf[id] = keys;
    }
    String response = await requester.sendRequestToServer(
        'enroll:request:{"appName":"$appName","deviceName":"$deviceName","namespaces":${jsonEncode(namespaces)},"otp":"$otp",$keyFields,"encryptedAPKAMSymmetricKey":"$encryptedApkamSymmetricKey"$expiry}');
    String enrollmentId =
        jsonDecode(response.replaceFirst('data:', ''))['enrollmentId'];
    recordKeys(enrollmentId);
    String approval = await owner.sendRequestToServer(
        'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"$encryptedPrivateKey","encryptedDefaultSelfEncryptionKey":"$encryptedSelfKey"}');
    expect(jsonDecode(approval.replaceFirst('data:', ''))['status'], 'approved');
    return enrollmentId;
  }

  /// Sends one `enroll:request` on a connection APKAM-authenticated as
  /// [predecessorId], and returns the raw server response.
  /// [namespaces] is optional, mirroring the wire: a retrofit that omits
  /// it inherits its predecessor's grants, and one that states them must
  /// state exactly them.
  ///
  /// The successor is minted an ML-DSA-65 keypair of its own, as a real
  /// re-key would be, and its secret half is recorded in [mlDsaSecretKeyOf]
  /// when the server admits it.
  Future<String> selfEnroll(String predecessorId,
      {Map<String, String>? namespaces,
      String? appName,
      String? deviceName,
      int? apkamKeysExpiryInMillis,
      Map<String, dynamic>? apsk,
      String? apskLegacy}) async {
    OutboundConnectionFactory predecessor = await newConnection();
    expect(await authenticate(predecessor, predecessorId), 'data:success',
        reason: 'the predecessor must be able to authenticate before it self-enrols');
    final mlDsa = await MlDsa65PureDartAlgo().generateKeyPair();
    String nsField =
        namespaces == null ? '' : ',"namespaces":${jsonEncode(namespaces)}';
    String expiry = apkamKeysExpiryInMillis == null
        ? ''
        : ',"apkamKeysExpiryInMillis":$apkamKeysExpiryInMillis';
    String apskField = apsk == null ? '' : ',"apsk":${jsonEncode(apsk)}';
    // JSON-encoded HERE because this is the request envelope, which is JSON.
    // What the server must not do is encode it again when it publishes the
    // value; the tests below assert exactly that.
    String apskLegacyField =
        apskLegacy == null ? '' : ',"apskLegacy":${jsonEncode(apskLegacy)}';
    String response = (await predecessor.sendRequestToServer(
            'enroll:request:{"appName":"${appName ?? 'successor-${Uuid().v4().hashCode}'}","deviceName":"${deviceName ?? 'device-${Uuid().v4().hashCode}'}","apkamPublicKey":"${base64Encode(mlDsa.publicKey)}","signingAlgo":"mldsa65"$nsField$expiry$apskField$apskLegacyField}'))
        .trim();
    if (response.startsWith('data:')) {
      mlDsaSecretKeyOf[jsonDecode(
          response.replaceFirst('data:', ''))['enrollmentId']] = mlDsa.secretKey;
    }
    return response;
  }

  /// Opens a fresh connection and authenticates it as [enrollmentId]; a
  /// retrofit successor's first authentication stamps it.
  Future<void> authenticateAsEnrollment(String enrollmentId) async {
    expect(await authenticate(await newConnection(), enrollmentId),
        'data:success',
        reason: 'the successor must be able to authenticate');
  }

  /// A connection APKAM-authenticated as [enrollmentId], so that enrollment
  /// can itself act as the approver in [createApprovedEnrollment] — which
  /// approves over whatever connection it is handed. That is how an APPROVAL
  /// edge is built over the wire: an owner connection carries no enrollment
  /// id, so anything it approves records no approver.
  Future<OutboundConnectionFactory> connectionAs(String enrollmentId) async {
    OutboundConnectionFactory c = await newConnection();
    expect(
        (await c.authenticateConnection(
                authType: AuthType.apkam,
                enrollmentId: enrollmentId,
                privateKey: privateKeyOf(enrollmentId)))
            .trim(),
        'data:success');
    return c;
  }

  /// [selfEnroll] for the cases that are expected to succeed.
  /// [namespaces] is optional, mirroring the wire: a retrofit that omits
  /// it inherits its predecessor's grants, and one that states them must
  /// state exactly them.
  Future<String> selfEnrollId(String predecessorId,
      {Map<String, String>? namespaces,
      String? appName,
      String? deviceName,
      int? apkamKeysExpiryInMillis,
      Map<String, dynamic>? apsk,
      String? apskLegacy}) async {
    String response = await selfEnroll(predecessorId,
        namespaces: namespaces,
        appName: appName,
        deviceName: deviceName,
        apkamKeysExpiryInMillis: apkamKeysExpiryInMillis,
        apsk: apsk,
        apskLegacy: apskLegacy);
    Map decoded = jsonDecode(response.replaceFirst('data:', ''));
    expect(decoded['status'], 'approved',
        reason: 'a self-enrollment is auto-approved with no human step');
    expect(decoded['enrollmentId'], isNotEmpty);
    return decoded['enrollmentId'];
  }

  /// The enrollment record as stored, including its metadata — the only place
  /// the written ttl and the recorded predecessor are observable.
  Future<({Map<String, dynamic> value, Map<String, dynamic> metaData})>
      enrollmentRecord(OutboundConnectionFactory owner, String id) async {
    String response = (await owner.sendRequestToServer(
            'llookup:all:$id.new.enrollments.__manage$atSign'))
        .trim()
        .replaceFirst('data:', '');
    Map decoded = jsonDecode(response);
    return (
      value: jsonDecode(decoded['data']) as Map<String, dynamic>,
      metaData: decoded['metaData'] as Map<String, dynamic>,
    );
  }

  tearDown(() async {
    for (final c in open) {
      await c.close();
    }
    open = [];
  });

  group('A self-enrollment is auto-approved and usable', () {
    test('an approved predecessor is replaced by a successor that can authenticate',
        () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});

      String successorId =
          await selfEnrollId(predecessorId);

      // The successor is not merely recorded: it authenticates.
      expect(await authenticate(await newConnection(), successorId),
          'data:success');
    });

    test('the successor records what it replaced, and inherits its approver',
        () async {
      OutboundConnectionFactory owner = await ownerConnection();

      // ⚠️ The predecessor is admitted by an ENROLLMENT rather than by the
      // owner. An owner connection records no approver, so a predecessor made
      // the ordinary way inherits null — and an assertion against null holds
      // whether the successor inherits its predecessor's approver or nothing
      // at all. Dropping inheritance entirely used to pass here.
      final String approverId = await createApprovedEnrollment(owner,
          namespaces: {'*': 'rw', '__manage': 'rw'});
      OutboundConnectionFactory approver = await newConnection();
      expect(
          (await approver.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: approverId,
                  privateKey: privateKeyOf(approverId)))
              .trim(),
          'data:success');

      String predecessorId =
          await createApprovedEnrollment(approver, namespaces: {'wavi': 'rw'});
      expect(
          (await enrollmentRecord(owner, predecessorId))
              .value['parentEnrollmentId'],
          approverId,
          reason: 'precondition: the predecessor has a REAL approver, which '
              'is what makes inheriting it distinguishable from inheriting '
              'nothing');

      String successorId = await selfEnrollId(predecessorId);

      final successor = await enrollmentRecord(owner, successorId);
      expect(successor.value['retrofitPredecessorEnrollmentId'], predecessorId,
          reason: 'the replacement edge, which does NOT cascade');
      expect(successor.value['parentEnrollmentId'], approverId,
          reason: 'a retrofit produces a PEER, so the successor stands where '
              'its predecessor stood: whoever admitted the predecessor '
              'admitted this. Null here would make a retrofit an escape hatch '
              'from the approval cascade');
      expect(successor.value['namespaces'], {'wavi': 'rw'},
          reason: 'the successor carries its predecessor\'s grants, so it '
              'holds rw here and not the r an earlier contract let a '
              'caller ask for');
      expect(successor.value['approval']['state'], 'approved');
    });

    test('a self-enrolled successor needs no encrypted APKAM symmetric key',
        () async {
      // A PQ self-enrollment conveys its legacy material client-side, sealed
      // to its own new key package, so the field the ordinary path demands is
      // absent here.
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      String successorId = await selfEnrollId(predecessorId);

      final successor = await enrollmentRecord(owner, successorId);
      expect(successor.value['encryptedAPKAMSymmetricKey'], isNull);
    });

    test(
        'a retrofit keeps its own (appName, deviceName) where the ordinary path may not',
        () async {
      // Uniqueness of (appName, deviceName) among live enrollments ends on
      // this branch by design: a retrofit is the same app re-enrolling itself,
      // and sibling clones of one keyfile share those names.
      OutboundConnectionFactory owner = await ownerConnection();
      String appName = 'retrofit-${Uuid().v4().hashCode}';
      String deviceName = 'device-${Uuid().v4().hashCode}';
      String predecessorId = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'},
          appName: appName,
          deviceName: deviceName);

      // Same names, twice, on the self-enrollment branch: both approved.
      await selfEnrollId(predecessorId,
          appName: appName,
          deviceName: deviceName);
      await selfEnrollId(predecessorId,
          appName: appName,
          deviceName: deviceName);

      // Control: the ORDINARY path still refuses those same names, so the
      // assertions above record a difference between the two branches rather
      // than a duplicate check that never fires.
      String otp = (await owner.sendRequestToServer('otp:get'))
          .replaceFirst('data:', '')
          .trim();
      OutboundConnectionFactory ordinary = await newConnection();
      String response = await ordinary.sendRequestToServer(
          'enroll:request:{"appName":"$appName","deviceName":"$deviceName","namespaces":{"wavi":"rw"},"otp":"$otp","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"$encryptedApkamSymmetricKey"}');
      expect(response.trim(), startsWith('error:'),
          reason: 'the ordinary path must still reject duplicate names');
    });
  });

  group('A self-enrollment may not escalate beyond its predecessor', () {
    test('a namespace the predecessor does not hold is refused', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});

      String response =
          await selfEnroll(predecessorId, namespaces: {'buzz': 'rw'});
      Map error = jsonDecode(response.replaceFirst('error:', ''));
      expect(error['errorCode'], 'AT0009');
      expect(
          error['errorDescription'],
          contains('Requested namespace "buzz:rw" exceeds the predecessor '
              'enrollment\'s grants'));
    });

    test('broader access letters on a held namespace are refused', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId = await createApprovedEnrollment(owner,
          namespaces: {'atmosphere': 'r'});

      String response =
          await selfEnroll(predecessorId, namespaces: {'atmosphere': 'rw'});
      Map error = jsonDecode(response.replaceFirst('error:', ''));
      expect(error['errorCode'], 'AT0009');
      expect(error['errorDescription'],
          contains('Requested namespace "atmosphere:rw" exceeds'));
    });

    test('a wildcard predecessor cannot mint __manage', () async {
      // `*` does not imply `__manage` anywhere else in the server, and it must
      // not here — otherwise any `*` keyfile could self-spawn an enrollment
      // that administers every other enrollment.
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'*': 'rw'});

      String response =
          await selfEnroll(predecessorId, namespaces: {'__manage': 'rw'});
      Map error = jsonDecode(response.replaceFirst('error:', ''));
      expect(error['errorCode'], 'AT0009');
      expect(error['errorDescription'],
          contains('Requested namespace "__manage:rw" exceeds'));
    });

    test('a request naming a subset of a wildcard predecessor is refused', () async {
      // A * predecessor used to cover any ordinary namespace at its letters, so
      // this succeeded and minted a successor that could not do what the
      // enrollment it replaced could.
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'*': 'rw'});

      String response = await selfEnroll(predecessorId,
          namespaces: {'a-namespace-never-named': 'rw'});
      Map error = jsonDecode(response.replaceFirst('error:', ''));
      expect(error['errorCode'], 'AT0009');
      expect(error['errorDescription'], contains('carries its grants'));
    });

    test('a wildcard predecessor is inherited verbatim when nothing is named',
        () async {
      // The positive half: the rule is equality, not a refusal of everything.
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'*': 'rw'});

      String successorId = await selfEnrollId(predecessorId);
      final successor = await enrollmentRecord(owner, successorId);
      expect(successor.value['namespaces'], {'*': 'rw'});
    });

    test('an empty namespace set inherits, rather than being refused',
        () async {
      // Stating nothing is how a request asks to inherit: a retrofit does not
      // choose its grants, so it need not name them.
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});

      String response = await selfEnroll(predecessorId, namespaces: {});
      expect(response, startsWith('data:'),
          reason: 'an empty map states nothing, and the successor takes its '
              'predecessor\'s grants: $response');
      final successorId =
          jsonDecode(response.replaceFirst('data:', ''))['enrollmentId'];
      final successor = await enrollmentRecord(owner, successorId);
      expect(successor.value['namespaces'], {'wavi': 'rw'});
    });
  });

  group('A self-enrolled successor expires, and may not outlive its predecessor', () {
    // One hour, so a successor asking for longer, or for "never", has
    // something to be clamped against.
    const int oneHourMs = 3600000;
    // ⚠️ A LOWER bound tight enough to mean something. Every successor here is
    // bounded by what is LEFT of the predecessor's hour, and the predecessor
    // is seconds old, so the answer must be nearly the whole hour. A bare
    // `greaterThan(0)` is satisfied by a bug that clamps every successor to
    // one millisecond — it cannot tell "bounded correctly" from "destroyed".
    const int almostAnHourMs = oneHourMs - 60000;

    test('a successor inherits the predecessor\'s key-expiry posture', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'}, apkamKeysExpiryInMillis: oneHourMs);

      String successorId = await selfEnrollId(predecessorId);
      final successor = await enrollmentRecord(owner, successorId);
      // Bounded by what is LEFT of the predecessor, not by its full term: the
      // successor's clock restarts at its own write, so inheriting the whole
      // hour would put its deadline past the predecessor's by the
      // predecessor's age. Behaviour CHANGED; this asserted `oneHourMs`
      // exactly before the deadline bound landed.
      expect(successor.value['apkamKeysExpiryInMillis'],
          lessThanOrEqualTo(oneHourMs));
      expect(successor.value['apkamKeysExpiryInMillis'],
          greaterThan(almostAnHourMs),
          reason: 'bounded, not zeroed and not clamped to some tiny value: it '
              'is what is left of the hour, and the predecessor is seconds '
              'old');
      // The posture is not merely recorded, it is written as the record's ttl
      // — the hole that made an inherited expiry into immortality.
      expect(successor.metaData['ttl'], lessThanOrEqualTo(oneHourMs));
      expect(successor.metaData['ttl'], greaterThan(almostAnHourMs));
      expect(successor.metaData['expiresAt'], isNotNull);
    });

    test('a successor may state a SHORTER expiry than its predecessor', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'}, apkamKeysExpiryInMillis: oneHourMs);

      String successorId = await selfEnrollId(predecessorId,
          apkamKeysExpiryInMillis: 60000);
      final successor = await enrollmentRecord(owner, successorId);
      expect(successor.value['apkamKeysExpiryInMillis'], 60000);
      expect(successor.metaData['ttl'], 60000);
    });

    test('a successor may not state an expiry that outlives its predecessor', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'}, apkamKeysExpiryInMillis: oneHourMs);

      String successorId = await selfEnrollId(predecessorId,
          apkamKeysExpiryInMillis: 999999999);
      final successor = await enrollmentRecord(owner, successorId);
      // Clamped to what is LEFT of the predecessor, not refused: a client
      // asking for longer without knowing is corrected rather than broken.
      expect(successor.value['apkamKeysExpiryInMillis'],
          lessThanOrEqualTo(oneHourMs));
      expect(successor.value['apkamKeysExpiryInMillis'],
          greaterThan(almostAnHourMs));
      expect(successor.metaData['ttl'], lessThanOrEqualTo(oneHourMs));
      expect(successor.metaData['ttl'], greaterThan(almostAnHourMs),
          reason: 'clamped to what is left of the hour, not to some tiny '
              'value: an over-ask is corrected, not punished');
    });

    test('a successor may not state "never expires" against a bounded predecessor',
        () async {
      // Zero is the keystore's "never expires" — the route by which a stolen,
      // hour-bound keyfile would mint itself a permanent credential.
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'}, apkamKeysExpiryInMillis: oneHourMs);

      String successorId = await selfEnrollId(predecessorId,
          apkamKeysExpiryInMillis: 0);
      final successor = await enrollmentRecord(owner, successorId);
      expect(successor.value['apkamKeysExpiryInMillis'],
          lessThanOrEqualTo(oneHourMs));
      expect(successor.metaData['ttl'], greaterThan(almostAnHourMs),
          reason: 'the ask for "never expires" is not honoured at all, and '
              'what replaces it is the predecessor\'s remaining hour rather '
              'than an arbitrarily small number');
      expect(successor.metaData['ttl'], lessThanOrEqualTo(oneHourMs));
      expect(successor.metaData['expiresAt'], isNotNull);
    });

    test('the successor\'s DEADLINE never passes its predecessor\'s',
        () async {
      // The property the term comparison could not express. A term restarts
      // its clock at the successor's own write, so an inherited term always
      // lands later in absolute time than the predecessor's deadline — by
      // exactly the predecessor's age. This is the assertion that a
      // term-only check cannot satisfy.
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'}, apkamKeysExpiryInMillis: oneHourMs);
      final predecessor = await enrollmentRecord(owner, predecessorId);

      String successorId = await selfEnrollId(predecessorId,
          apkamKeysExpiryInMillis: 999999999);
      final successor = await enrollmentRecord(owner, successorId);

      final DateTime predecessorExpiry =
          DateTime.parse(predecessor.metaData['expiresAt']).toUtc();
      final DateTime successorExpiry =
          DateTime.parse(successor.metaData['expiresAt']).toUtc();
      expect(successorExpiry.isAfter(predecessorExpiry), isFalse,
          reason: 'the successor must not outlive the credential it replaced. '
              'Predecessor $predecessorExpiry, successor $successorExpiry');
    });

    /// Catalogue: features/enrollment/requested_key_expiry_bound.feature
    test(
        'A self-enrollment asking for a key expiry outside the bound is '
        'refused', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'}, apkamKeysExpiryInMillis: oneHourMs);

      String response =
          await selfEnroll(predecessorId, apkamKeysExpiryInMillis: -1);
      expect(response, startsWith('error:'), reason: response);
      expect(response, contains('AT0022'));
      expect(
          response,
          contains('apkamKeysExpiryInMillis must be a whole number of '
              'milliseconds from 0 to 3155760000000'));
    });
  });

  group('A successor\'s first authentication leaves its predecessor approved',
      () {
    Future<String> stateOf(OutboundConnectionFactory owner, String id) async =>
        (await enrollmentRecord(owner, id)).value['approval']['state'];

    /// Authenticates as [id] and reports what happened; a refused APKAM
    /// authentication may close the socket rather than answer.
    Future<String> tryAuthenticateAs(String id) async {
      try {
        return await authenticate(await newConnection(), id);
      } catch (e) {
        return 'threw: $e';
      }
    }

    test(
        'A scoped predecessor stays approved when its successor first '
        'authenticates', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'}, apkamKeysExpiryInMillis: 3600000);
      final String? expiryBefore =
          (await enrollmentRecord(owner, predecessorId)).metaData['expiresAt'];
      expect(expiryBefore, isNotNull,
          reason: 'precondition: the predecessor carries a deadline, so '
              '"where it was" compares a moment');
      String successorId = await selfEnrollId(predecessorId);

      await authenticateAsEnrollment(successorId);

      expect(
          (await enrollmentRecord(owner, successorId))
              .value['predecessorSettledAt'],
          isA<String>(),
          reason: 'precondition: the successor\'s first authentication '
              'reached the code that runs at it');
      expect(await stateOf(owner, predecessorId), 'approved',
          reason: 'a successor\'s first authentication changes nothing about '
              'its predecessor');
      expect((await enrollmentRecord(owner, predecessorId)).metaData['expiresAt'],
          expiryBefore,
          reason: 'its record expires exactly when it did');
      expect(await tryAuthenticateAs(predecessorId), 'data:success',
          reason: 'a new connection authenticates as the predecessor');
    });

    test('A connection authenticated as the predecessor keeps working',
        () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      OutboundConnectionFactory c = await connectionAs(predecessorId);
      String key = 'retrofit-probe-${Uuid().v4().hashCode}.wavi$atSign';
      expect(await c.sendRequestToServer('update:$key keeps-working'),
          startsWith('data:'),
          reason: 'precondition: C is live and authorised for wavi');
      String successorId = await selfEnrollId(predecessorId);

      await authenticateAsEnrollment(successorId);

      String answer = await c.sendRequestToServer('llookup:$key');
      expect(answer, contains('data:keeps-working'),
          reason: 'C is still authenticated as an approved predecessor, so its '
              'next command is answered. Got: $answer');
    });

    test('the successor records WHEN it first authenticated, under a stable '
        'at-rest name',
        () async {
      // Raw-literal pin. Every other assertion reads this through the typed
      // getter, so writer and reader are the same hand-maintained pair in
      // enroll_datastore_value.g.dart: rename the JSON key symmetrically and
      // they all still pass, while every already-stored record silently loses
      // its stamp.
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      String successorId = await selfEnrollId(predecessorId);

      expect((await enrollmentRecord(owner, successorId)).value,
          isNot(contains('predecessorSettledAt')),
          reason: 'absent until the successor first authenticates, so an '
              'unstamped successor is distinguishable from a stamped one at '
              'rest');

      await authenticateAsEnrollment(successorId);

      final settled = (await enrollmentRecord(owner, successorId)).value;
      expect(settled['predecessorSettledAt'], isA<String>(),
          reason: 'the at-rest key name and its ISO-8601 encoding are what a '
              'record written by an earlier server is read back through');
      expect(DateTime.parse(settled['predecessorSettledAt']).isUtc, isTrue);
    });

    test('revoking an enrollment does not restart its expiry either',
        () async {
      // The carry covers revoke, deny and unrevoke as well as update, and the
      // CHANGELOG says so. Without a test here, deleting the whole
      // `operation != 'approve'` block would leave the suite green.
      OutboundConnectionFactory owner = await ownerConnection();
      String id = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'}, apkamKeysExpiryInMillis: 3600000);

      final DateTime before =
          DateTime.parse((await enrollmentRecord(owner, id)).metaData['expiresAt']);
      expect(before.isAfter(DateTime.now().toUtc()), isTrue,
          reason: 'precondition: it has a live deadline to move');

      await Future.delayed(Duration(seconds: 2));

      String response = await owner
          .sendRequestToServer('enroll:revoke:{"enrollmentId":"$id"}');
      expect(response, startsWith('data:'), reason: response);

      expect(
          DateTime.parse(
              (await enrollmentRecord(owner, id)).metaData['expiresAt']),
          before,
          reason: 'revoking says nothing about expiry and must move nothing; '
              'the two-second delay makes any re-derivation from "now" '
              'visible');
    });

    test('an enrollment cannot postpone its own expiry with enroll:update',
        () async {
      // A write that says nothing about expiry must not move expiry. The
      // metadata builder re-derives expiresAt from the retained ttl, so
      // without an asserted carry one enroll:update per lifetime would renew
      // a bounded credential indefinitely.
      OutboundConnectionFactory owner = await ownerConnection();
      String id = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'}, apkamKeysExpiryInMillis: 3600000);
      final DateTime deadline = DateTime.parse(
          (await enrollmentRecord(owner, id)).metaData['expiresAt']);

      await Future.delayed(Duration(seconds: 2));

      OutboundConnectionFactory holder = await newConnection();
      expect(
          (await holder.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: id,
                  privateKey: privateKeyOf(id)))
              .trim(),
          'data:success');
      String response = await holder.sendRequestToServer(
          'enroll:update:{"enrollmentId":"$id","metadata":{"note":"x"}}');
      expect(response, startsWith('data:'), reason: response);

      expect(
          DateTime.parse(
              (await enrollmentRecord(owner, id)).metaData['expiresAt']),
          deadline,
          reason: 'amending an enrollment must leave its deadline exactly '
              'where it was; a two-second delay makes any re-derivation from '
              '"now" visible');
    });

    test('storing a successor does not revoke the predecessor', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});

      await selfEnrollId(predecessorId);

      expect(await stateOf(owner, predecessorId), 'approved',
          reason: 'storing a successor leaves its predecessor approved');
      expect((await enrollmentRecord(owner, predecessorId)).metaData['expiresAt'],
          isNull, reason: 'and nothing puts it on a clock either');
    });

    test(
        'Each copy of a scoped predecessor\'s keyfile retrofits into its own '
        'successor', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'sshnp': 'rw'});
      String firstId = await selfEnrollId(predecessorId);
      await authenticateAsEnrollment(firstId);
      expect(
          (await enrollmentRecord(owner, firstId)).value['predecessorSettledAt'],
          isA<String>(),
          reason: 'precondition: the first successor has authenticated');

      String secondId = await selfEnrollId(predecessorId);

      expect(secondId, isNot(firstId));
      expect(
          (await enrollmentRecord(owner, secondId))
              .value['retrofitPredecessorEnrollmentId'],
          predecessorId,
          reason: 'the second successor replaces the same predecessor');
      expect(await stateOf(owner, predecessorId), 'approved');
      expect(await stateOf(owner, firstId), 'approved');
      expect(await stateOf(owner, secondId), 'approved');
    });
  });

  group('A self-enrollment moves a legacy key to a post-quantum one', () {
    /// Sends `enroll:request` with [keyFields] over a connection
    /// authenticated as [predecessorId], and expects it refused with AT0009
    /// and [message], nothing stored, and that connection still answered as
    /// an approved [predecessorId].
    Future<void> expectRefused(OutboundConnectionFactory owner,
        String predecessorId, String keyFields, String message) async {
      OutboundConnectionFactory c = await newConnection();
      expect(await authenticate(c, predecessorId), 'data:success',
          reason: 'precondition: the predecessor authenticates');
      String appName = 'refused-${Uuid().v4()}';

      String response = (await c.sendRequestToServer(
              'enroll:request:{"appName":"$appName","deviceName":"device","apkamPublicKey":$keyFields}'))
          .trim();

      expect(response, startsWith('error:'), reason: response);
      Map error = jsonDecode(response.replaceFirst('error:', ''));
      expect(error['errorCode'], 'AT0009');
      expect(error['errorDescription'],
          contains('Enrollment $predecessorId $message'));
      String roster = await owner.sendRequestToServer('enroll:list');
      expect(roster, contains(predecessorId),
          reason: 'precondition: the roster lists the predecessor, so it '
              'would list a successor too');
      expect(roster, isNot(contains(appName)),
          reason: 'no enrollment is stored');
      expect(
          (await enrollmentRecord(owner, predecessorId))
              .value['approval']['state'],
          'approved');
      expect(await c.sendRequestToServer('scan'), startsWith('data:'),
          reason: 'the connection still answers the predecessor');
    }

    /// Scenario: features/enrollment/retrofit_predecessor.feature
    test('An enrollment with a post-quantum key may not be retrofitted',
        () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId = await createApprovedEnrollment(owner,
          namespaces: {'wavi': 'rw'}, postQuantum: true);
      final requested = await MlDsa65PureDartAlgo().generateKeyPair();

      await expectRefused(
          owner,
          predecessorId,
          '"${base64Encode(requested.publicKey)}","signingAlgo":"mldsa65"',
          'authenticates with a post-quantum key, and only an enrollment with '
              'a legacy key may be replaced without an approver');
    });

    /// Scenario: features/enrollment/retrofit_predecessor.feature
    test('A retrofit that asks for a legacy key is refused', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});

      await expectRefused(
          owner,
          predecessorId,
          '"${mintApkamKeys().publicKey}","signingAlgo":"rsa2048"',
          'asked to be replaced by one with a legacy key, and a replacement '
              'without an approver must enrol a post-quantum key');
    });
  });

  /// Revoking an enrollment revokes everything it approved, to any depth,
  /// and nothing that replaced it. The unit suite pins the decisions; only
  /// over the wire is the CONSEQUENCE observable — a cascaded enrollment stops
  /// authenticating.
  group('Revocation cascades to descendants', () {
    Future<String> stateOf(OutboundConnectionFactory owner, String id) async =>
        (await enrollmentRecord(owner, id)).value['approval']['state'];

    /// Authenticates as [id] and reports what happened. A refused APKAM
    /// authentication may close the socket rather than answer, so a throw is
    /// a refusal too and must not be read as a broken fixture.
    Future<String> tryAuthenticateAs(String id) async {
      try {
        return await authenticate(await newConnection(), id);
      } catch (e) {
        return 'threw: $e';
      }
    }

    test('Revoking a predecessor leaves its successors approved', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      String successorId = await selfEnrollId(predecessorId);
      String siblingId = await selfEnrollId(predecessorId);
      await authenticateAsEnrollment(successorId);

      String response = await owner
          .sendRequestToServer('enroll:revoke:{"enrollmentId":"$predecessorId"}');
      expect(response, startsWith('data:'), reason: response);
      expect(
          jsonDecode(response.replaceFirst('data:', ''))
              .containsKey('cascadedEnrollmentIds'),
          false,
          reason: 'the replacement edge does not cascade, so the revoke took '
              'nothing with it');

      expect(await stateOf(owner, predecessorId), 'revoked',
          reason: 'control: the named target really was revoked, so a passing '
              'assertion below is not a revoke that did nothing');
      expect(await stateOf(owner, successorId), 'approved');
      expect(await stateOf(owner, siblingId), 'approved');
      expect(await tryAuthenticateAs(successorId), 'data:success',
          reason: 'a successor is a peer of what it replaced, not a '
              'descendant of it');
      expect(await tryAuthenticateAs(siblingId), 'data:success');
    });

    test('a successor may not itself retrofit', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      String successorId = await selfEnrollId(predecessorId);

      expect(await tryAuthenticateAs(successorId), 'data:success',
          reason: 'precondition: the first retrofit is allowed and its '
              'successor authenticates');

      String second = await selfEnroll(successorId);
      expect(second, startsWith('error:'),
          reason: 'a replacement may not be replaced without an approver; '
              'got: $second');
      expect(second, contains('is itself a replacement'), reason: second);
    });

    test('un-revoking a descendant is refused while the one that APPROVED it '
        'stays revoked', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String approverId = await createApprovedEnrollment(owner,
          namespaces: {'__manage': 'rw', 'wavi': 'rw'});
      String admittedId = await createApprovedEnrollment(
          await connectionAs(approverId),
          namespaces: {'wavi': 'rw'});
      await owner
          .sendRequestToServer('enroll:revoke:{"enrollmentId":"$approverId"}');
      expect(await stateOf(owner, admittedId), 'revoked', reason: 'precondition');

      String refused = await owner
          .sendRequestToServer('enroll:unrevoke:{"enrollmentId":"$admittedId"}');
      expect(refused, startsWith('error:'),
          reason: 'without this the cascade is one-way: un-revoking an '
              'enrollment while the one that APPROVED it stays revoked '
              'restores the orphan the cascade removed. Got: $refused');

      // The control: once the approver is back, what it admitted may be too.
      // Otherwise the refusal above would be satisfied by an un-revoke that
      // never works at all.
      expect(
          await owner.sendRequestToServer(
              'enroll:unrevoke:{"enrollmentId":"$approverId"}'),
          startsWith('data:'));
      expect(
          await owner.sendRequestToServer(
              'enroll:unrevoke:{"enrollmentId":"$admittedId"}'),
          startsWith('data:'));
      expect(await stateOf(owner, admittedId), 'approved');
    });

    test('a connection already open on a cascaded enrollment is dropped',
        () async {
      // The cascade changes a stored status; on its own that binds nothing
      // until the holder next reconnects. A descendant sitting on an open
      // authenticated connection would go on working in the meantime, which
      // is most of what the cascade exists to stop.
      OutboundConnectionFactory owner = await ownerConnection();
      String approverId = await createApprovedEnrollment(owner,
          namespaces: {'__manage': 'rw', 'wavi': 'rw'});
      String successorId = await createApprovedEnrollment(
          await connectionAs(approverId),
          namespaces: {'wavi': 'rw'});

      OutboundConnectionFactory successor = await connectionAs(successorId);

      String key = 'drop-probe-${Uuid().v4().hashCode}.wavi$atSign';
      // The control, on this very connection and this very command: without
      // it a failure afterwards could be an unauthorised verb rather than a
      // dropped connection.
      expect(await successor.sendRequestToServer('update:$key before'),
          startsWith('data:'),
          reason: 'precondition: the successor\'s connection is live and '
              'authorised for this key');

      await owner
          .sendRequestToServer('enroll:revoke:{"enrollmentId":"$approverId"}');

      String after;
      try {
        after = await successor.sendRequestToServer('update:$key after',
            maxWaitMilliSeconds: 3000);
      } catch (e) {
        // The server closes the socket, so the write or the read may throw
        // rather than answer. That is the drop, not a broken fixture.
        after = 'threw: $e';
      }
      expect(after, isNot(startsWith('data:')),
          reason: 'the connection held by a cascaded enrollment must not '
              'survive the revoke. Got: $after');
    });

    test('the enrollment record carries no revocation time; the history does',
        () async {
      // A revocation time used to live on the enrollment VALUE, which
      // `enroll:list` serialises whole — so it left the server on every
      // listing. It is now a record of its own, and this pins BOTH halves
      // over the wire: the field is gone from what a client is served, and
      // the revocation is still reported where it now lives.
      //
      // Read on the OWNER's connection, which is what sees every record:
      // `enroll:list` narrows to the caller's own unless the caller is
      // legacy-PKAM or holds `__manage`.
      // Two revoked records are wanted, one of them reached by the cascade —
      // so the pair is an approver and an enrollment it ADMITTED. A retrofit
      // pair would not do: a successor is a peer of what it replaced and the
      // cascade does not travel that edge, so the second record would still
      // be approved and the loop below would assert nothing.
      OutboundConnectionFactory owner = await ownerConnection();
      String approverId = await createApprovedEnrollment(owner,
          namespaces: {'__manage': 'rw', 'wavi': 'rw'});
      String admittedId = await createApprovedEnrollment(
          await connectionAs(approverId),
          namespaces: {'wavi': 'rw'});

      Future<Map> listed() async => jsonDecode(
          (await owner.sendRequestToServer('enroll:list'))
              .replaceFirst('data:', '')
              .trim()) as Map;

      await owner
          .sendRequestToServer('enroll:revoke:{"enrollmentId":"$approverId"}');

      final Map after = await listed();
      final matched = after.entries
          .where((e) =>
              e.key.contains(approverId) || e.key.contains(admittedId))
          .toList();
      expect(matched.length, 2,
          reason: 'both the named target and the enrollment the cascade took '
              'must still be listed, or the loop below asserts nothing');
      for (final e in matched) {
        expect((e.value as Map)['status'], 'revoked',
            reason: 'the positive control: these records really are revoked, '
                'so the absence below is about the field and not about a '
                'revoke that never landed');
        expect((e.value as Map).containsKey('revokedAt'), isFalse,
            reason: '${e.key} must not serve a revocation time. A copy on the '
                'enrollment would disagree with the history the moment an '
                'un-revoke landed, and it would leave with the record when '
                'the APKAM key-expiry posture reaped it');
      }

      // And the revocation IS reported, from the history, for a namespace
      // both of them held.
      OutboundConnectionFactory asOther = await newConnection();
      String other =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      expect(
          (await asOther.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: other,
                  privateKey: privateKeyOf(other)))
              .trim(),
          'data:success');
      final Map info = jsonDecode(
          (await asOther.sendRequestToServer('enroll:infons:wavi'))
              .replaceFirst('data:', '')
              .trim()) as Map;
      expect(info['lastRevokedAt'], isNotNull);
      expect(() => DateTime.parse(info['lastRevokedAt'] as String),
          returnsNormally,
          reason: 'the wire contract is ISO-8601');
    });

    test('enroll:infons reports the namespace\'s last revocation over the wire',
        () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String holderA =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      String holderB =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});

      // infons needs an APKAM connection holding the namespace, so it is asked
      // as holderA — not on the owner's CRAM connection, which is refused.
      OutboundConnectionFactory asA = await newConnection();
      expect(
          (await asA.authenticateConnection(
                  authType: AuthType.apkam,
                  enrollmentId: holderA,
                  privateKey: privateKeyOf(holderA)))
              .trim(),
          'data:success');

      Future<Map> infons() async => jsonDecode(
          (await asA.sendRequestToServer('enroll:infons:wavi'))
              .replaceFirst('data:', '')
              .trim()) as Map;

      // The key is always present. Its VALUE is not asserted to be null here:
      // this atSign is shared across the whole pack and earlier tests in this
      // very file revoke wavi holders, so 'wavi' usually arrives with a
      // revocation already on record. The null case is pinned in the unit
      // suite, where the store is this test's own.
      final before = await infons();
      expect(before.containsKey('lastRevokedAt'), isTrue,
          reason: 'an absent key and a key a client failed to parse are the '
              'same thing to a careless reader; the key is always there');

      await owner.sendRequestToServer('enroll:revoke:{"enrollmentId":"$holderB"}');

      // Every value compared here comes from the SAME authority — this verb,
      // on this server. Comparing against DateTime.now() in this process
      // would be measuring clock agreement between two machines.
      final after = await infons();
      expect(after['lastRevokedAt'], isNotNull);
      expect(() => DateTime.parse(after['lastRevokedAt'] as String),
          returnsNormally,
          reason: 'the wire contract is ISO-8601');
      expect(after['lastRevokedAt'], isNot(before['lastRevokedAt']),
          reason: 'it MOVED — otherwise this passes on whatever the namespace '
              'already carried when the test started');

      // The counter-event, over the wire. An un-revoke withdraws the
      // revocation from this answer, so the namespace goes back to reporting
      // exactly what it reported before — which is also why a client must ask
      // whether this CHANGED rather than whether it grew.
      await owner
          .sendRequestToServer('enroll:unrevoke:{"enrollmentId":"$holderB"}');
      final withdrawn = await infons();
      expect(withdrawn['lastRevokedAt'], before['lastRevokedAt'],
          reason: 'the whole of holderB\'s revocation is withdrawn, and no '
              'other wavi holder was revoked in between, so the namespace '
              'reports what it did before it happened');

      // Put it back, so the rest of the pack sees the state this test found.
      await owner
          .sendRequestToServer('enroll:revoke:{"enrollmentId":"$holderB"}');

      // And the roster is untouched by any of it — `enroll:listns` returns
      // what it always did, which is what lets this land without a client
      // change.
      final roster = jsonDecode(
          (await asA.sendRequestToServer('enroll:listns:wavi'))
              .replaceFirst('data:', '')
              .trim()) as List;
      expect(roster, isNotEmpty);
      for (final row in roster) {
        expect((row as Map).keys.toSet(),
            {'enrollmentId', 'access', 'apkamPubKey', 'metadata'});
      }
    });

    test('enroll:infons is refused on a connection that is not APKAM',
        () async {
      OutboundConnectionFactory owner = await ownerConnection();
      final response = await owner.sendRequestToServer('enroll:infons:wavi');
      expect(response, startsWith('error:'),
          reason: 'the namespace-scoped verbs are gated on an APKAM '
              'enrollment holding the namespace, and the owner\'s CRAM '
              'connection holds no enrollment at all. Got: $response');
    });

    test('an ordinary revoke response carries no cascade field', () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String id =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});

      String response =
          await owner.sendRequestToServer('enroll:revoke:{"enrollmentId":"$id"}');
      expect(
          (jsonDecode(response.replaceFirst('data:', '')) as Map)
              .containsKey('cascadedEnrollmentIds'),
          isFalse,
          reason: 'an enrollment that approved nothing has no descendants, '
              'and its revoke response must keep the shape it always had');
    });
  });

  group('A key-package request may omit the RSA-wrapped symmetric key', () {
    test('a request advertising a key package is accepted without one',
        () async {
      OutboundConnectionFactory owner = await ownerConnection();
      String otp = (await owner.sendRequestToServer('otp:get'))
          .replaceFirst('data:', '')
          .trim();

      OutboundConnectionFactory requester = await newConnection();
      String response = await requester.sendRequestToServer(
          'enroll:request:{"appName":"kp-${Uuid().v4().hashCode}","deviceName":"device-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"otp":"$otp","apkamPublicKey":"${mintApkamKeys().publicKey}","metadata":{"keyPackage":"a-key-package"}}');
      Map decoded = jsonDecode(response.replaceFirst('data:', ''));
      expect(decoded['status'], 'pending');
      expect(decoded['enrollmentId'], isNotEmpty);
    });

    test('without a key package the symmetric key is still mandatory',
        () async {
      // The control: a client that sends neither has no route to a symmetric
      // key at all, and failing here beats enrolling into a state it cannot
      // decrypt.
      OutboundConnectionFactory owner = await ownerConnection();
      String otp = (await owner.sendRequestToServer('otp:get'))
          .replaceFirst('data:', '')
          .trim();

      OutboundConnectionFactory requester = await newConnection();
      String response = await requester.sendRequestToServer(
          'enroll:request:{"appName":"kp-${Uuid().v4().hashCode}","deviceName":"device-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"otp":"$otp","apkamPublicKey":"${mintApkamKeys().publicKey}"}');
      expect(
          response.trim(),
          contains(
              'encrypted apkam symmetric key is mandatory for new client enroll:request'));
    });
  });

  group('The published _apsk is whatever the client composed', () {
    Future<String> apskValue(
        OutboundConnectionFactory owner, String enrollmentId) async {
      return (await owner
              .sendRequestToServer('llookup:public:_apsk.$enrollmentId.a.__e$atSign'))
          .trim()
          .replaceFirst('data:', '');
    }

    test('the value sent on enroll:request is published verbatim', () async {
      // A shape with a field the atServer has no code for, on purpose: the
      // value is opaque, so what a verifier resolves must be what the enrollee
      // composed and nothing the server could have derived from the record.
      Map<String, dynamic> composed = {
        'v': 1,
        'signingAlgo': 'mldsa65',
        'publicKey': 'Y2xpZW50LWNvbXBvc2VkLWtleQ==',
        'extraFieldTheServerMustNotDrop': ['a', 'b'],
      };

      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      String successorId = await selfEnrollId(predecessorId, apsk: composed);

      expect(jsonDecode(await apskValue(owner, successorId)), composed);
    });

    test('an enrollment that sends no apsk gets no _apsk record', () async {
      // The atServer composes nothing from (apkamPublicKey, signingAlgo):
      // PKAM verification reads the enrollment record, so this key is the
      // enrollee's to publish from its own connection, or to go without.
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      String successorId = await selfEnrollId(predecessorId);

      expect(
          await apskValue(owner, successorId),
          contains('key not found : public:_apsk.$successorId.a.__e$atSign '
              'does not exist in keystore'));
    });

    test('apskLegacy is published as the BARE string a deployed consumer reads',
        () async {
      // This is the arm only the wire can settle. Every deployed `_apsk`
      // consumer base64-decodes what it fetches as an RSA key, so what has to
      // be true is a property of the BYTES a verifier resolves, not of the
      // enrollment record: no quotes, no escaping, nothing the server added.
      const bare =
          'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAfunctionaltestkey';

      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      String successorId = await selfEnrollId(predecessorId,
          apskLegacy: bare);

      final resolved = await apskValue(owner, successorId);
      expect(resolved, bare);
      expect(resolved, isNot(jsonEncode(bare)),
          reason: 'a quoted string is not what a bare-RSA parser reads, and '
              'a jsonDecode-based assertion would pass on both');
    });

    test('a request carrying BOTH apsk and apskLegacy is refused', () async {
      // One record publishes one value, so this is a client error rather than
      // a precedence question — and it is refused at the verb, which is the
      // only place the client finds out.
      OutboundConnectionFactory owner = await ownerConnection();
      String predecessorId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});

      final response = await selfEnroll(predecessorId,
          apsk: {
            'v': 1,
            'keys': [
              {'kid': 'k', 'use': 'sign', 'alg': 'mldsa65', 'pub': 'cA=='}
            ]
          },
          apskLegacy: 'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A');

      expect(response, startsWith('error:'));
      expect(response, contains('mutually exclusive'),
          reason: 'matched on the message: several unrelated refusals on this '
              'path are also errors, so a startsWith check alone would go '
              'green on the wrong one');
    });
  });

  group('PKAM trusts the enrollment record over the wire claim', () {
    test('an enrollment with no recorded signingAlgo stays rsa2048 even when '
        'the wire claims mldsa65', () async {
      // The record is authoritative for an APKAM connection. If the claim
      // picked the verify routine, this legitimate RSA enrollment would be
      // verified as ML-DSA and fail.
      OutboundConnectionFactory owner = await ownerConnection();
      String enrollmentId =
          await createApprovedEnrollment(owner, namespaces: {'wavi': 'rw'});
      final record = await enrollmentRecord(owner, enrollmentId);
      expect(record.value['signingAlgo'], isNull,
          reason: 'the enrollment under test must have no recorded algorithm');

      OutboundConnectionFactory client = await newConnection();
      String challenge = (await client.sendRequestToServer(
              'from:$atSign:clientConfig:${jsonEncode({'version': '3.0.57'})}'))
          .replaceAll('data:', '');
      String signature = AuthenticationUtils.generatePKAMDigest(
          privateKeyOf(enrollmentId), challenge);

      expect(
          (await client.sendRequestToServer(
                  'pkam:signingAlgo:mldsa65:enrollmentId:$enrollmentId:$signature'))
              .trim(),
          'data:success');
    });
  });
}
