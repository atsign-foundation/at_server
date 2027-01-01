import 'dart:async';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/enroll/enrollment_manager.dart';
import 'package:at_secondary/src/enroll/enrollment_revocation_event.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/verb/handler/enroll_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:test/test.dart';

import 'client_auth_test_support.dart';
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

  /// An approved enrollment holding [namespaces] and an RSA key, admitted by
  /// primary.
  Future<(String, ClientAuthKey)> enrolledWithKey(
      String appName, Map<String, String> namespaces,
      {Duration? expiry}) async {
    final key = await ClientAuthKey.rsa();
    final String id = await enrolledWith(etu, key,
        recordedAlgo: key.algo,
        appName: appName,
        namespaces: namespaces,
        expiry: expiry);
    return (id, key);
  }

  /// Sends `enroll:request` with a fresh ML-DSA-65 keypair over [connection],
  /// already authenticated as the predecessor, and returns the successor's
  /// id and keypair.
  Future<(String, ClientAuthKey)> retrofitOver(
      ClientConnection connection) async {
    final key = await ClientAuthKey.mlDsa65();
    final body =
        dataIn(await sendOver(etu.evh, requestCommand(key), connection));
    expect(body['status'], EnrollmentStatus.approved.name,
        reason: 'a retrofit is approved on the spot');
    return (body['enrollmentId'] as String, key);
  }

  Future<int> storedCount() async =>
      (await enMgr.getAllEnrollmentKeys(includeExpired: true)).length;

  /// Sends [command], an `enroll:request`, over [connection], authenticated
  /// as [predecessorId], and expects it refused with AT0009 and a description
  /// ending [message], nothing stored, [predecessorId] approved and
  /// [connection] still answering it.
  Future<void> expectRetrofitRefused(ClientConnection connection,
      String predecessorId, String command, String message) async {
    await keyValueStore.put('phone.wavi$alice', AtData()..data = '123');
    final int stored = await storedCount();

    final error = errorIn(await sendOver(etu.evh, command, connection));

    expect(error.code, 'AT0009');
    expect(error.description, endsWith(message));
    expect(await storedCount(), stored, reason: 'no enrollment is stored');
    expect(await stateOf(predecessorId), EnrollmentStatus.approved.name);
    expect(connection.isInValid(), isFalse,
        reason: 'the connection stays open');
    expect(await sendOver(etu.llvh, 'llookup:phone.wavi$alice', connection),
        startsWith('data:123'));
  }

  const String heldKeyIsPostQuantum =
      'authenticates with a post-quantum key, and only an enrollment with a '
      'legacy key may be replaced without an approver';

  const String requestedKeyIsLegacy =
      'a replacement without an approver must enrol a post-quantum key';

  /// [predecessorId] retrofitted as one successor on each of [devices]
  /// devices, none of which has authenticated.
  Future<List<String>> retrofittedOnDevices(
      String predecessorId, ClientAuthKey predecessorKey, int devices) async {
    final List<String> successors = [];
    for (var i = 0; i < devices; i++) {
      final (String s, _) =
          await retrofitOver(await connectionAs(predecessorId, predecessorKey));
      successors.add(s);
    }
    return successors;
  }

  /// Leaves the store as an atServer from 3.16.4 up to this release left it
  /// once [predecessorId]'s retrofit successor first authenticated: the
  /// successor stamped, and the predecessor revoked as superseded by it.
  /// Returns the successor's id.
  Future<String> supersededByEarlierAtServer(
      String predecessorId, ClientAuthKey predecessorKey) async {
    final (String s, _) =
        await retrofitOver(await connectionAs(predecessorId, predecessorKey));
    await enMgr.stampFirstAuthentication(s);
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
    final (s, sKey) = await retrofitOver(await connectionAs(e1, e1Key));

    await connectionAs(s, sKey);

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
    await connectionAs(e1, e1Key);
  });

  test('A connection authenticated as the predecessor keeps working', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    final ClientConnection c = await connectionAs(e1, e1Key);
    await keyValueStore.put('phone.wavi$alice', AtData()..data = '123');
    Future<String> llookupOverC() =>
        sendOver(etu.llvh, 'llookup:phone.wavi$alice', c);

    expect(await llookupOverC(), startsWith('data:123'),
        reason: 'precondition: C reads the wavi record before the retrofit');
    final (s, sKey) = await retrofitOver(await connectionAs(e1, e1Key));

    await connectionAs(s, sKey);
    expect(await stampOf(s), isNotNull,
        reason: 'precondition: S has first authenticated');

    expect(await llookupOverC(), startsWith('data:123'),
        reason: 'C is still authenticated as an approved E1, so its next '
            'command is answered');
  });

  test(
      'Each copy of a scoped predecessor\'s keyfile retrofits into its own '
      'successor', () async {
    final (e1, e1Key) = await enrolledWithKey('sshnp-app', {'sshnp': 'rw'});
    final (s1, s1Key) = await retrofitOver(await connectionAs(e1, e1Key));
    await connectionAs(s1, s1Key);
    expect(await stampOf(s1), isNotNull,
        reason: 'precondition: S1 has authenticated');

    final ClientConnection deviceB = await connectionAs(e1, e1Key);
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
    final (s1, s1Key) = await retrofitOver(await connectionAs(e1, e1Key));

    final error = errorIn(await sendOver(
        etu.evh,
        requestCommand(await ClientAuthKey.mlDsa65()),
        await connectionAs(s1, s1Key)));

    expect(error.code, 'AT0009');
    expect(
        error.description,
        endsWith('is itself a replacement, and a replacement may not be '
            'replaced without an approver'));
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
    final (s, sKey) = await retrofitOver(await connectionAs(e1, e1Key));
    expect(await expiryOf(s), isNull, reason: 'precondition: S never expires');

    await connectionAs(s, sKey);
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

  test('An owner restores a predecessor revoked as superseded', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    final String earlier = await supersededByEarlierAtServer(e1, e1Key);

    actAsOwner();
    await etu.unrevokeEnrollment(etu.primaryEnId, e1);

    expect(await stateOf(e1), EnrollmentStatus.approved.name);
    final (s2, _) = await retrofitOver(await connectionAs(e1, e1Key));
    expect(s2, isNot(earlier));
    expect(
        (await enMgr.getEnrollmentById(s2)).retrofitPredecessorEnrollmentId, e1,
        reason: 'the new successor replaces E1');
  });

  group('An enrollment with a legacy key may be retrofitted', () {
    for (final (row, mint, recorded) in [
      ('rsa2048', ClientAuthKey.rsa, 'rsa2048'),
      ('ecc_secp256r1', ClientAuthKey.ecc, 'ecc_secp256r1'),
      ('absent', ClientAuthKey.rsa, null),
    ]) {
      test(row, () async {
        final e1Key = await mint();
        final String e1 =
            await enrolledWith(etu, e1Key, recordedAlgo: recorded);
        expect((await enMgr.getEnrollmentById(e1)).signingAlgo, recorded,
            reason: 'precondition: what E1\'s record names');

        final (s, sKey) = await retrofitOver(await connectionAs(e1, e1Key));

        final successor = await enMgr.getEnrollmentById(s);
        expect(successor.approval?.state, EnrollmentStatus.approved.name);
        expect(successor.retrofitPredecessorEnrollmentId, e1);
        expect(successor.namespaces, {'wavi': 'rw'});
        await connectionAs(s, sKey);
      });
    }
  });

  group('An enrollment with a post-quantum key may not be retrofitted', () {
    for (final (row, mint, withOtp) in [
      ('mldsa65, and no OTP', ClientAuthKey.mlDsa65, false),
      ('rsa2048, and no OTP', ClientAuthKey.rsa, false),
      ('mldsa65, and an unspent OTP', ClientAuthKey.mlDsa65, true),
    ]) {
      test(row, () async {
        final e2Key = await ClientAuthKey.mlDsa65();
        final String e2 =
            await enrolledWith(etu, e2Key, recordedAlgo: e2Key.algo);
        final String? otp = withOtp ? await etu.getOtp() : null;

        await expectRetrofitRefused(
            await connectionAs(e2, e2Key),
            e2,
            requestCommand(await mint(), otp: otp),
            'Enrollment $e2 $heldKeyIsPostQuantum');
      });
    }
  });

  test(
      'An enrollment moved to a post-quantum key may no longer be retrofitted, '
      'on a connection opened before the move too', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    final ClientConnection c = await connectionAs(e1, e1Key);
    final ClientConnection d = await connectionAs(e1, e1Key);
    final moved = await ClientAuthKey.mlDsa65();
    final String update = await updateCommand(e1, moved);
    dataIn(await sendOver(etu.evh, update, d));
    expect((await enMgr.getEnrollmentById(e1)).signingAlgo, 'mldsa65',
        reason: 'precondition: E1 has moved itself');

    await expectRetrofitRefused(
        c,
        e1,
        requestCommand(await ClientAuthKey.mlDsa65()),
        'Enrollment $e1 $heldKeyIsPostQuantum');
  });

  test(
      'a retrofit waiting on the enrollment-mutation section is judged by the '
      'key an enroll:update ahead of it stored', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    final ClientConnection c = await connectionAs(e1, e1Key);
    final ClientConnection d = await connectionAs(e1, e1Key);
    final String update =
        await updateCommand(e1, await ClientAuthKey.mlDsa65());
    final String request = requestCommand(await ClientAuthKey.mlDsa65());

    final manager = _HoldsFirstMutation();
    AtSecondaryServerImpl.getInstance().enrollmentManager = manager;
    final evh = EnrollVerbHandler(keyValueStore, manager, notificationManager);

    final updating = sendOver(evh, update, d);
    await manager.firstInside.future;
    final requesting = sendOver(evh, request, c);
    await manager.secondWaiting.future;
    expect((await manager.getEnrollmentById(e1)).signingAlgo, 'rsa2048',
        reason: 'precondition: E1 holds its legacy key until the '
            'enroll:update, held inside the section, goes on');
    manager.release.complete();

    dataIn(await updating);
    final error = errorIn(await requesting);
    expect(error.code, 'AT0009');
    expect(error.description, endsWith('Enrollment $e1 $heldKeyIsPostQuantum'));
  });

  group('A retrofit that asks for a legacy key is refused', () {
    for (final (row, mint, signingAlgo) in [
      ('rsa2048', ClientAuthKey.rsa, 'rsa2048'),
      ('ecc_secp256r1', ClientAuthKey.ecc, 'ecc_secp256r1'),
      (
        'RSA, under a signingAlgo the atServer does not know',
        ClientAuthKey.rsa,
        'an-unknown-algorithm'
      ),
    ]) {
      test(row, () async {
        final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});

        await expectRetrofitRefused(
            await connectionAs(e1, e1Key),
            e1,
            requestCommand(await mint(), signingAlgo: signingAlgo),
            requestedKeyIsLegacy);
      });
    }
  });

  test('a retrofit that names no signingAlgo asks for a legacy key', () async {
    final (e1, e1Key) = await enrolledWithKey('wavi-app', {'wavi': 'rw'});
    final requested = await ClientAuthKey.rsa();

    await expectRetrofitRefused(
        await connectionAs(e1, e1Key),
        e1,
        'enroll:request:{"appName":"rf-app","deviceName":"rf-device",'
        '"apkamPublicKey":"${requested.publicKey}"}',
        requestedKeyIsLegacy);
  });
}

/// An [EnrollmentManager] over the shared store which holds the first
/// mutation inside the enrollment-mutation section until [release].
class _HoldsFirstMutation extends EnrollmentManager {
  _HoldsFirstMutation() : super(keyValueStore, alice);

  /// Completes when the first mutation is inside the section.
  final Completer<void> firstInside = Completer<void>();

  /// Completes when a second mutation has asked for the section.
  final Completer<void> secondWaiting = Completer<void>();

  final Completer<void> release = Completer<void>();

  bool _first = true;

  @override
  Future<T> serialiseMutation<T>(Future<T> Function() action) {
    if (_first) {
      _first = false;
      return super.serialiseMutation(() async {
        firstInside.complete();
        await release.future;
        return action();
      });
    }
    final Future<T> result = super.serialiseMutation(action);
    if (!secondWaiting.isCompleted) secondWaiting.complete();
    return result;
  }
}
