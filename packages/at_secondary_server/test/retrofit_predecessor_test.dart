import 'dart:convert';
import 'dart:typed_data';

import 'package:at_chops/at_chops.dart' show MlDsa65PureDartAlgo;
import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/enroll/enrollment_revocation_event.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:at_secondary/src/verb/handler/pkam_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'enrollment_test_utils.dart';
import 'test_utils.dart';

/// Scenarios: features/enrollment/retrofit_predecessor.feature
void main() {
  verbTestsSetUpLogging();

  setUpAll(() async {
    await verbTestsSetUpAll();
  });

  final etu = ETU();

  setUp(() async {
    await verbTestsSetUp();
    await etu.init();
  });

  tearDown(() async {
    await verbTestsTearDown();
  });

  Future<String?> stateOf(String id) async =>
      (await enMgr.getEnrollmentById(id)).approval?.state;

  Future<DateTime?> expiryOf(String id) async =>
      (await keyValueStore.get(enMgr.buildEnrollmentKey(id)))
          ?.metaData
          ?.expiresAt;

  Future<String?> approverOf(String id) async =>
      (await enMgr.getEnrollmentById(id)).parentEnrollmentId;

  Future<DateTime?> stampOf(String id) async =>
      (await enMgr.getEnrollmentById(id)).predecessorSettledAt;

  Future<List<EnrollmentRevocationEvent>> eventsFor(String id) async =>
      (await enMgr.revocationEvents())
          .where((e) => e.enrollmentId == id)
          .toList();

  /// An approved enrollment holding [namespaces], admitted by primary, whose
  /// record holds a real ML-DSA public key.
  Future<(String, dynamic)> enrolledWithKey(
      String appName, Map<String, String> namespaces,
      {Duration? expiry}) async {
    final mlDsa = await MlDsa65PureDartAlgo().generateKeyPair();
    final String id = await etu.createPendingEnrollment(
        appName: appName,
        deviceName: 'device',
        namespaces: namespaces,
        apkamKeysExpiryDuration: expiry,
        apkamPublicKey: base64Encode(mlDsa.publicKey),
        signingAlgo: 'mldsa65');
    inboundConnection.metaData.authType = AuthType.apkam;
    await etu.approveEnrollment(etu.primaryEnId, id);
    return (id, mlDsa);
  }

  /// Authenticates [connection] as [enrollmentId] through the production PKAM
  /// handler, signing a fresh per-connection challenge with [mlDsa].
  Future<void> authenticate(
      InboundConnection connection, String enrollmentId, dynamic mlDsa) async {
    final String sessionId = Uuid().v4();
    const challenge = 'a-per-connection-challenge';
    await keyValueStore.put(
        'private:$sessionId$alice', AtData()..data = challenge);
    final signature = await MlDsa65PureDartAlgo().signBytes(
        Uint8List.fromList(utf8.encode('$sessionId$alice:$challenge')),
        secretKey: mlDsa.secretKey);
    connection.metaData
      ..isAuthenticated = false
      ..sessionID = sessionId;
    final r = Response();
    await PkamVerbHandler(keyValueStore).processVerb(
        r,
        getVerbParam(
            VerbSyntax.pkam,
            'pkam:signingAlgo:mldsa65:enrollmentId:$enrollmentId:'
            '${base64Encode(signature)}'),
        connection);
    expect(r.data, 'success', reason: '${r.errorMessage}');
  }

  /// A connection of its own, standing for one device, authenticated as
  /// [enrollmentId].
  Future<InboundConnection> deviceAs(String enrollmentId, dynamic mlDsa) async {
    final InboundConnection device = DummyInboundConnection();
    await authenticate(device, enrollmentId, mlDsa);
    return device;
  }

  /// Sends `enroll:request` with a fresh ML-DSA keypair over [connection],
  /// already authenticated as the predecessor, and returns the successor's
  /// id and keypair.
  Future<(String, dynamic)> retrofitOver(InboundConnection connection) async {
    final mlDsa = await MlDsa65PureDartAlgo().generateKeyPair();
    final ep = EnrollParams()
      ..appName = 'rf-app'
      ..deviceName = 'rf-device'
      ..apkamPublicKey = base64Encode(mlDsa.publicKey)
      ..signingAlgo = 'mldsa65';
    final r = Response();
    await etu.evh.processVerb(
        r,
        getVerbParam(
            VerbSyntax.enroll, 'enroll:request:${jsonEncode(ep.toJson())}'),
        connection);
    expect(r.isError, false, reason: '${r.errorMessage}');
    final Map body = jsonDecode(r.data!);
    expect(body['status'], EnrollmentStatus.approved.name,
        reason: 'a retrofit is approved on the spot');
    return (body['enrollmentId'] as String, mlDsa);
  }

  /// [predecessorId] retrofitted as one successor on each of [devices]
  /// devices, none of which has authenticated.
  Future<List<String>> retrofittedOnDevices(
      String predecessorId, dynamic predecessorKey, int devices) async {
    final List<String> successors = [];
    for (var i = 0; i < devices; i++) {
      final (String s, _) =
          await retrofitOver(await deviceAs(predecessorId, predecessorKey));
      successors.add(s);
    }
    return successors;
  }

  /// Leaves the store as an atServer from 3.16.4 up to this release left it
  /// once [predecessorId]'s retrofit successor first authenticated: the
  /// successor stamped, and the predecessor revoked as superseded by it.
  /// Returns the successor's id.
  Future<String> supersededByEarlierAtServer(
      String predecessorId, dynamic predecessorKey) async {
    final (String s, _) =
        await retrofitOver(await deviceAs(predecessorId, predecessorKey));
    await enMgr.settlePredecessorOnFirstAuth(s);
    await enMgr.serialiseMutation(() => enMgr.revokeAll([predecessorId],
        byEnrollmentId: s,
        cascadedFrom: null,
        at: DateTime.now().toUtc(),
        type: EnrollmentRevocationEventType.superseded));
    expect(await stateOf(predecessorId), EnrollmentStatus.revoked.name,
        reason: 'precondition: the predecessor is stored revoked');
    expect((await eventsFor(predecessorId)).map((e) => e.type),
        [EnrollmentRevocationEventType.superseded],
        reason: 'precondition: its history holds one supersession');
    expect(await stampOf(s), isNotNull,
        reason: 'precondition: its successor is stamped');
    return s;
  }

  void actAsOwner() => inboundConnection.metaData
    ..isAuthenticated = true
    ..authType = AuthType.apkam;

  test(
      'A scoped predecessor stays approved when its successor first '
      'authenticates', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'},
        expiry: Duration(hours: 1));
    final DateTime? e1Expiry = await expiryOf(e1);
    expect(e1Expiry, isNotNull,
        reason: 'precondition: E1 carries a deadline, so "where it was" '
            'compares a moment rather than two nulls');
    final (s, sKey) = await retrofitOver(await deviceAs(e1, e1Key));

    await authenticate(DummyInboundConnection(), s, sKey);

    expect(await stampOf(s), isNotNull,
        reason: 'precondition: S\'s first authentication reached the code '
            'that runs at a successor\'s first authentication');
    expect(await stateOf(e1), EnrollmentStatus.approved.name,
        reason: 'a successor\'s first authentication changes nothing about '
            'its predecessor');
    expect(await expiryOf(e1), e1Expiry,
        reason: 'E1\'s record expires exactly when it did');
    expect(await eventsFor(e1), isEmpty,
        reason: 'and no revocation of E1 is recorded');
    await authenticate(DummyInboundConnection(), e1, e1Key);
  });

  test('A connection authenticated as the predecessor keeps working', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    final InboundConnection c = await deviceAs(e1, e1Key);
    await keyValueStore.put('phone.wavi$alice', AtData()..data = '123');
    Future<String?> llookupOverC() async {
      final r = Response();
      await etu.llvh.processVerb(
          r, getVerbParam(VerbSyntax.llookup, 'llookup:phone.wavi$alice'), c);
      return r.data;
    }

    expect(await llookupOverC(), '123',
        reason: 'precondition: C reads the wavi record before the retrofit');
    final (s, sKey) = await retrofitOver(await deviceAs(e1, e1Key));

    await authenticate(DummyInboundConnection(), s, sKey);
    expect(await stampOf(s), isNotNull,
        reason: 'precondition: S has first authenticated');

    expect(await llookupOverC(), '123',
        reason: 'C is still authenticated as an approved E1, so its next '
            'command is answered');
  });

  test(
      'Each copy of a scoped predecessor\'s keyfile retrofits into its own '
      'successor', () async {
    final (e1, e1Key) = await enrolledWithKey('sshnp-app', {'sshnp': 'rw'});
    final (s1, s1Key) = await retrofitOver(await deviceAs(e1, e1Key));
    await authenticate(DummyInboundConnection(), s1, s1Key);
    expect(await stampOf(s1), isNotNull,
        reason: 'precondition: S1 has authenticated');

    final InboundConnection deviceB = await deviceAs(e1, e1Key);
    final (s2, _) = await retrofitOver(deviceB);

    expect(s2, isNot(s1));
    expect(
        (await enMgr.getEnrollmentById(s2)).retrofitPredecessorEnrollmentId, e1,
        reason: 'S2 replaces E1, as S1 does');
    expect(await stateOf(e1), EnrollmentStatus.approved.name);
    expect(await stateOf(s1), EnrollmentStatus.approved.name);
    expect(await stateOf(s2), EnrollmentStatus.approved.name);
  });

  test('A successor may not itself be retrofitted', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    final (s1, s1Key) = await retrofitOver(await deviceAs(e1, e1Key));

    await expectLater(
        () async => retrofitOver(await deviceAs(s1, s1Key)),
        throwsA(isA<UnAuthorizedException>().having(
            (e) => e.message,
            'message',
            contains('is itself a replacement, and a replacement may not be '
                'replaced without an approver'))));
  });

  test('The enrollments a predecessor approved stay with it', () async {
    final (e1, e1Key) =
        await enrolledWithKey('root-app', {'*': 'rw', '__manage': 'rw'});
    expect((await enMgr.getEnrollmentById(e1)).isRootEnrollment, isTrue,
        reason: 'precondition: E1 holds full privilege');
    expect(await expiryOf(e1), isNull,
        reason: 'precondition: E1 never expires');
    final String e3 = await etu.createPendingEnrollment(
        appName: 'e3-app',
        deviceName: 'device',
        namespaces: {'wavi': 'rw'},
        apkamKeysExpiryDuration: null);
    actAsOwner();
    await etu.approveEnrollment(e1, e3);
    expect(await approverOf(e3), e1, reason: 'precondition: E1 approved E3');
    final (s, sKey) = await retrofitOver(await deviceAs(e1, e1Key));
    expect(await expiryOf(s), isNull, reason: 'precondition: S never expires');

    await authenticate(DummyInboundConnection(), s, sKey);
    expect(await stampOf(s), isNotNull,
        reason: 'precondition: S has first authenticated');

    expect(await approverOf(e3), e1,
        reason: 'E3 stays with the enrollment that approved it');

    actAsOwner();
    await etu.revokeEnrollment(s, e1);
    expect(await stateOf(e3), EnrollmentStatus.revoked.name,
        reason: 'revoking E1 takes what it approved, as for any approver');
    expect((await eventsFor(e3)).single.cascadedFrom, e1,
        reason: 'E3 went by the cascade from E1');
    expect(await stateOf(s), EnrollmentStatus.approved.name,
        reason: 'S is not in E1\'s cascade');
  });

  test('Revoking a predecessor leaves its successors approved', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    final [s1, s2] = await retrofittedOnDevices(e1, e1Key, 2);

    actAsOwner();
    await etu.revokeEnrollment(etu.primaryEnId, e1);

    expect(await stateOf(e1), EnrollmentStatus.revoked.name);
    expect(await stateOf(s1), EnrollmentStatus.approved.name);
    expect(await stateOf(s2), EnrollmentStatus.approved.name);
  });

  test('Revoking a successor leaves its predecessor and its siblings approved',
      () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    final [s1, s2] = await retrofittedOnDevices(e1, e1Key, 2);

    actAsOwner();
    await etu.revokeEnrollment(etu.primaryEnId, s1);

    expect(await stateOf(s1), EnrollmentStatus.revoked.name);
    expect(await stateOf(e1), EnrollmentStatus.approved.name);
    expect(await stateOf(s2), EnrollmentStatus.approved.name);
  });

  test(
      'A predecessor revoked as superseded by an earlier atServer stays '
      'revoked', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    await supersededByEarlierAtServer(e1, e1Key);

    await AtSecondaryServerImpl.getInstance().prepareStoreForFirstConnection();

    expect(await stateOf(e1), EnrollmentStatus.revoked.name);
  });

  test('An owner restores a predecessor revoked as superseded', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    final String earlier = await supersededByEarlierAtServer(e1, e1Key);

    actAsOwner();
    await etu.unrevokeEnrollment(etu.primaryEnId, e1);

    expect(await stateOf(e1), EnrollmentStatus.approved.name);
    final (s2, _) = await retrofitOver(await deviceAs(e1, e1Key));
    expect(s2, isNot(earlier));
    expect(
        (await enMgr.getEnrollmentById(s2)).retrofitPredecessorEnrollmentId, e1,
        reason: 'the new successor replaces E1');
  });
}
