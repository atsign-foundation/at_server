import 'dart:async';
import 'dart:io' show HttpStatus;

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/enroll/enrollment_manager.dart';
import 'package:at_secondary/src/server/http_request_handler.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/enroll_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'enrollment_test_utils.dart';
import 'failing_put_key_store.dart';
import 'http_request_test.dart' show FakeHttpRequest;
import 'test_utils.dart';

/// Scenarios: features/enrollment/expired_enrollment_data.feature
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

  String at(String key, String location) => key.replaceFirst(
      '${EnrollmentConstants.perEnrollmentApproved}@', '$location@');

  Future<void> expectMovedTo(
      String location, List<String> keys, List<String> values) async {
    for (int i = 0; i < keys.length; i++) {
      expect(await keyValueStore.exists(keys[i]), false, reason: keys[i]);
      expect((await keyValueStore.get(at(keys[i], location)))?.data, values[i],
          reason: at(keys[i], location));
    }
  }

  /// Makes [manager]'s remove hooks the only ones on the shared store.
  void useHooksOf(EnrollmentManager manager) {
    keyValueStore.preRemoveHooks
      ..clear()
      ..add(manager.preRemoveHook);
    keyValueStore.postRemoveHooks
      ..clear()
      ..add(manager.postRemoveHook);
  }

  /// An EnrollmentManager over a store that parks the first removal of
  /// [key] just after it is removed, until [_ParkAfterRemove.release]. Its
  /// hooks replace the shared manager's on the shared store, so the
  /// expired-keys pass removes through it too.
  (EnrollmentManager, _ParkAfterRemove) parkedAfterRemoving(String key) {
    final _ParkAfterRemove store = _ParkAfterRemove(keyValueStore, key);
    final EnrollmentManager manager = EnrollmentManager(store, alice);
    useHooksOf(manager);
    return (manager, store);
  }

  /// Each of [keys] was written to d.__e exactly once.
  void expectEachMovedOnce(_ParkAfterRemove store, List<String> keys) {
    expect(store.puts, {
      for (final String key in keys)
        at(key, EnrollmentConstants.perEnrollmentDeleted): 1
    });
  }

  group('removing an enrollment', () {
    test('moves its data to d.__e and commits nothing for it', () async {
      const int ttl = 150;
      final String enId =
          (await etu.createEnrollments(n: 1, m: 1, ttl: ttl)).$1.first;
      final (keys, values) = await etu.createSomePerEnrollmentData(enId);
      await Future.delayed(const Duration(milliseconds: ttl + 1));

      await keyValueStore.deleteExpiredKeys();

      await expectMovedTo(EnrollmentConstants.perEnrollmentDeleted, keys, values);
      for (final String key in keys) {
        expect(atCommitLog.getLatestCommitEntry(key), isNull, reason: key);
        expect(
            atCommitLog.getLatestCommitEntry(
                at(key, EnrollmentConstants.perEnrollmentDeleted)),
            isNull,
            reason: 'no client of a removed enrollment syncs again');
      }
    });

    test('by a delete and by the sweep at once moves its data once', () async {
      const int ttl = 150;
      final String enId =
          (await etu.createEnrollments(n: 1, m: 1, ttl: ttl)).$1.first;
      final (keys, values) = await etu.createSomePerEnrollmentData(enId);
      await Future.delayed(const Duration(milliseconds: ttl + 1));
      final (manager, store) = parkedAfterRemoving(keys.first);

      final Future<void> delete =
          manager.serialiseMutation(() => manager.remove(enId: enId));
      await store.parked.future;
      final Future<void> sweep = keyValueStore.deleteExpiredKeys();
      await Future.delayed(const Duration(milliseconds: 100));
      store.release();
      await Future.wait([delete, sweep]);

      await expectMovedTo(EnrollmentConstants.perEnrollmentDeleted, keys, values);
      expect(await keyValueStore.exists(enMgr.buildEnrollmentKey(enId)), false);
    });
  });

  test('revoking an enrollment still commits the move to r.__e', () async {
    final String enId = (await etu.createEnrollments(n: 1)).$1.first;
    final (keys, values) = await etu.createSomePerEnrollmentData(enId);

    await etu.revokeEnrollment(etu.primaryEnId, enId);

    await expectMovedTo(EnrollmentConstants.perEnrollmentRevoked, keys, values);
    for (final String key in keys) {
      expect(atCommitLog.getLatestCommitEntry(key)?.operation, CommitOp.DELETE,
          reason: key);
      expect(
          atCommitLog.getLatestCommitEntry(
              at(key, EnrollmentConstants.perEnrollmentRevoked)),
          isNotNull,
          reason: 'an unrevoked enrollment syncs its data again');
    }
  });

  /// The first public key [createSomePerEnrollmentData] wrote, as a lookup
  /// names it: no `public:` prefix.
  String bare(String key) => key.substring(key.lastIndexOf(':') + 1);

  DummyInboundConnection cram() => DummyInboundConnection()
    ..metadata.isAuthenticated = true
    ..metadata.authType = AuthType.cram;

  Future<String?> run(String command, DummyInboundConnection c) async {
    final AbstractVerbHandler handler =
        command.startsWith('llookup:') ? etu.llvh : etu.lvh;
    final Response response = Response();
    await handler.processVerb(response, handler.parse(command), c);
    return response.data;
  }

  Future<(String, List<String>, List<String>)> expiredEnrollment() async {
    const int ttl = 150;
    final String enId =
        (await etu.createEnrollments(n: 1, m: 1, ttl: ttl)).$1.first;
    final (keys, values) = await etu.createSomePerEnrollmentData(enId);
    await Future.delayed(const Duration(milliseconds: ttl + 1));
    expect(await keyValueStore.exists(enMgr.buildEnrollmentKey(enId)), true,
        reason: 'the expired-keys pass has not run');
    return (enId, keys, values);
  }

  Future<void> expectRemovedAsBySweep(
      String enId, List<String> keys, List<String> values) async {
    await expectMovedTo(EnrollmentConstants.perEnrollmentDeleted, keys, values);
    expect(await keyValueStore.exists(enMgr.buildEnrollmentKey(enId)), false,
        reason: 'E\'s record is gone, exactly as after the sweep');
    for (final String key in [
      enMgr.buildEnrollmentKey(enId),
      ...keys,
      ...keys.map((k) => at(k, EnrollmentConstants.perEnrollmentDeleted)),
    ]) {
      expect(atCommitLog.getLatestCommitEntry(key), isNull, reason: key);
    }
  }

  group('The first lookup after an enrollment expires moves its data', () {
    test('another atSign\'s atServer sends lookup', () async {
      final (enId, keys, values) = await expiredEnrollment();

      await expectLater(run('lookup:${bare(keys.first)}', DummyInboundConnection()),
          throwsA(isA<KeyNotFoundException>()));

      await expectRemovedAsBySweep(enId, keys, values);
      expect(
          await run(
              'lookup:${bare(at(keys.first, EnrollmentConstants.perEnrollmentDeleted))}',
              DummyInboundConnection()),
          values.first,
          reason: 'a lookup of the d.__e key straight after finds it');
    });

    test('one of the owner\'s clients sends llookup', () async {
      final (enId, keys, values) = await expiredEnrollment();

      await expectLater(run('llookup:${keys.first}', cram()),
          throwsA(isA<KeyNotFoundException>()));

      await expectRemovedAsBySweep(enId, keys, values);
    });

    test('anyone sends an HTTP GET', () async {
      final (enId, keys, values) = await expiredEnrollment();
      final FakeHttpRequest request = FakeHttpRequest(
          'GET',
          Uri.parse('https://alice.atservers.swarm/'
              '${keys.first.replaceFirst('public:', '').replaceFirst(alice, '')}'));

      await AtServerHttpRequestHandler(alice, keyValueStore, enMgr)
          .handle(request);

      expect(request.response.statusCode, HttpStatus.notFound);
      await expectRemovedAsBySweep(enId, keys, values);
    });
  });

  test('A lookup of a live enrollment\'s data moves nothing', () async {
    final String enId = (await etu.createEnrollments(n: 1)).$1.first;
    final (keys, values) = await etu.createSomePerEnrollmentData(enId);

    expect(await run('lookup:${bare(keys.first)}', DummyInboundConnection()),
        values.first);

    expect(await keyValueStore.exists(enMgr.buildEnrollmentKey(enId)), true);
    for (int i = 0; i < keys.length; i++) {
      expect((await keyValueStore.get(keys[i]))?.data, values[i]);
    }
  });

  test(
      'A lookup of a live enrollment\'s data is answered while an enrollment '
      'mutation is in progress', () async {
    final String enId = (await etu.createEnrollments(n: 1)).$1.first;
    final (keys, _) = await etu.createSomePerEnrollmentData(enId);
    final Completer<void> gate = Completer<void>();
    bool nextMutationRan = false;
    final Future<void> held =
        Zone.root.run(() => enMgr.serialiseMutation(() => gate.future));
    final Future<void> next = Zone.root
        .run(() => enMgr.serialiseMutation(() async => nextMutationRan = true));

    await Zone.root
        .run(() => enMgr.moveExpiredEnrollmentData(keys.first))
        .timeout(const Duration(seconds: 2),
            onTimeout: () =>
                fail('the lookup completes while the enrollment lock is held'));

    expect(nextMutationRan, false,
        reason: 'another mutation waits while the gate is closed');
    gate.complete();
    await Future.wait([held, next]);
    expect(nextMutationRan, true);
  });

  test('a lookup moves nothing for a record not yet available', () async {
    final String enId = (await etu.createEnrollments(n: 1)).$1.first;
    final String ek = enMgr.buildEnrollmentKey(enId);
    await keyValueStore.putMeta(ek, AtMetaData()..ttb = 60000);
    expect((await enMgr.getEnrollmentById(enId)).approval?.state,
        EnrollmentStatus.expired.name,
        reason: 'the read labels a record that is not yet available expired');

    await enMgr.moveExpiredEnrollmentData('x.$enId.a.__e$alice');

    expect(await keyValueStore.exists(ek), true,
        reason: 'only a record whose expiry has passed is removed, as the '
            'expired-keys pass removes it');
  });

  test('A lookup and the expiry sweep reach an expired enrollment at once',
      () async {
    final (enId, keys, values) = await expiredEnrollment();
    final (manager, store) = parkedAfterRemoving(keys.first);

    final Future<void> lookup = manager.moveExpiredEnrollmentData(keys.first);
    await store.parked.future;
    final Future<void> sweep = keyValueStore.deleteExpiredKeys();
    await Future.delayed(const Duration(milliseconds: 100));
    store.release();
    await Future.wait([lookup, sweep]);

    await expectRemovedAsBySweep(enId, keys, values);
    expectEachMovedOnce(store, keys);
  });

  test('Two lookups reach an expired enrollment at once', () async {
    final (enId, keys, values) = await expiredEnrollment();
    final (manager, store) = parkedAfterRemoving(keys.first);

    /// What a lookup does before it reads: move, then refuse lapsed data.
    Future<void> lookUp() async {
      await manager.moveExpiredEnrollmentData(keys.first);
      await manager.refuseLapsedApprovedData(keys.first);
    }

    final Future<void> first = lookUp();
    await store.parked.future;
    final Future<void> second = lookUp();
    await Future.delayed(const Duration(milliseconds: 100));
    store.release();

    await Future.wait([
      for (final Future<void> each in [first, second])
        expectLater(each, throwsA(isA<KeyNotFoundException>()),
            reason: 'each lookup is told the a.__e key does not exist'),
    ]);
    await expectRemovedAsBySweep(enId, keys, values);
    expectEachMovedOnce(store, keys);
  });

  final DateTime hourAgo =
      DateTime.timestamp().subtract(const Duration(hours: 1));
  final DateTime hourAhead = DateTime.timestamp().add(const Duration(hours: 1));

  /// Changes nothing of [enId]'s stored record but its expiry.
  Future<void> setExpiry(String enId, DateTime expiresAt) async {
    final String ek = enMgr.buildEnrollmentKey(enId);
    final AtData record = (await keyValueStore.get(ek))!;
    record.metaData!.expiresAt = expiresAt;
    await keyValueStore.restore(ek, record);
  }

  /// Makes [enId]'s expiry pass as soon as [manager]'s pre-remove hook has
  /// answered for its record, which is before the keystore would remove it.
  void expireOnceHookAnswers(EnrollmentManager manager, String enId) {
    keyValueStore.preRemoveHooks
      ..clear()
      ..add((key, {required bool skipCommit}) async {
        try {
          await manager.preRemoveHook(key, skipCommit: skipCommit);
        } finally {
          if (key == manager.buildEnrollmentKey(enId)) {
            await setExpiry(enId, hourAgo);
          }
        }
      });
  }

  Future<bool> hasExpired(String enId) async =>
      (await (await keyValueStore.getExpiredKeys()).toList())
          .contains(enMgr.buildEnrollmentKey(enId));

  /// [enId]'s record, its two encryption keys and all of [data] are stored.
  Future<void> expectWhole(String enId, List<String> data,
      {String reason =
          'E\'s record, its encryption keys and its data stay in place'}) async {
    final List<String> missing = [
      for (final String key in [
        enMgr.buildEnrollmentKey(enId),
        enMgr.keyForPEK(enId),
        enMgr.keyForSEK(enId),
        ...data,
      ])
        if (!await keyValueStore.exists(key)) key
    ];
    expect(missing, isEmpty, reason: reason);
  }

  /// Approves a pending enrollment, expiring it between the approval reading
  /// it as pending and storing it, and holding the approval there until
  /// [remover] is waiting for the enrollment lock. Returns once both are done.
  Future<(EnrollmentManager, String)> approveAgainst(
      Future<void> Function(EnrollmentManager manager, String enId)
          remover) async {
    final _LockSignallingManager manager = _LockSignallingManager();
    atServer.enrollmentManager = manager;
    useHooksOf(manager);
    final String enId = await etu.createPendingEnrollment(
        appName: 'app',
        deviceName: 'device',
        namespaces: {'wavi': 'rw'},
        apkamKeysExpiryDuration: null,
        apskLegacy: 'signing key');
    final String ek = manager.buildEnrollmentKey(enId);

    Future<void>? removal;
    bool removerAtLock = false;
    etu.evh = EnrollVerbHandler(
        _BeforeGetMeta(keyValueStore, ek, () async {
          await setExpiry(enId, hourAgo);
          final Completer<void> atLock = Completer<void>();
          manager.nextLockRequest = atLock;
          // NOTE a removal started in the approval's zone would not wait for
          // the enrollment lock.
          removal = Zone.root.run(() => remover(manager, enId));
          await Future.any([atLock.future, removal!]);
          removerAtLock = atLock.isCompleted;
        }),
        manager,
        notificationManager);

    await etu.approveEnrollment(etu.primaryEnId, enId);
    expect(removerAtLock, true,
        reason: 'the removal is waiting for the enrollment lock when the '
            'approval is stored');
    await removal;
    return (manager, enId);
  }

  /// Expects the approval that [approveAgainst] stores to stand.
  Future<void> expectApprovalStandsAgainst(
      Future<void> Function(EnrollmentManager manager, String enId)
          remover) async {
    final (manager, enId) = await approveAgainst(remover);
    final String ek = manager.buildEnrollmentKey(enId);

    await expectWhole(enId, ['public:_apsk.$enId.a.__e$alice']);
    expect((await manager.getEnrollmentById(enId)).approval?.state,
        EnrollmentStatus.approved.name);
    final DateTime? storedExpiry =
        (await keyValueStore.getMeta(ek))!.expiresAt;
    expect(storedExpiry?.isBefore(DateTime.timestamp()) ?? false, false,
        reason: 'E has not expired');
    expect(
        (await (await keyValueStore.getKeys()).toList())
            .where((k) => k.contains('$enId.d.__e')),
        isEmpty,
        reason: 'none of E\'s data is at .d.__e');
  }

  test('An approval is stored while the expiry sweep is removing the enrollment',
      () async {
    await expectApprovalStandsAgainst(
        (manager, enId) => atServer.runHousekeepingSweep());
  });

  test('An approval is stored while a lookup is removing the enrollment',
      () async {
    await expectApprovalStandsAgainst((manager, enId) => manager
        .moveExpiredEnrollmentData('public:_apsk.$enId.a.__e$alice'));
  });

  test(
      'An approval whose expiry passes while the expiry sweep waits is removed '
      'whole by a later sweep', () async {
    final (manager, enId) = await approveAgainst((manager, enId) {
      expireOnceHookAnswers(manager, enId);
      return atServer.runHousekeepingSweep();
    });
    final String apsk = 'public:_apsk.$enId.a.__e$alice';

    await expectWhole(enId, [apsk]);
    expect(await hasExpired(enId), true,
        reason: 'E\'s expiry passed before the sweep ended');
    final String apskValue = (await keyValueStore.get(apsk))!.data!;

    useHooksOf(manager);
    await atServer.runHousekeepingSweep();

    await etu.verifyKeyStoreState([enId], [enId], cleanedUp: true);
    await expectRemovedAsBySweep(enId, [apsk], [apskValue]);
  });

  test('An enrollment is removed in its turn among enrollment mutations',
      () async {
    final _LockSignallingManager manager = _LockSignallingManager();
    useHooksOf(manager);
    final String enId = (await etu.createEnrollments(n: 1)).$1.first;
    final (keys, values) = await etu.createSomePerEnrollmentData(enId);
    final Completer<void> gate = Completer<void>();
    final Future<void> held =
        Zone.root.run(() => manager.serialiseMutation(() => gate.future));
    final Completer<void> atLock = Completer<void>();
    manager.nextLockRequest = atLock;

    final Future<void> removal =
        Zone.root.run(() => manager.remove(enId: enId));
    await Future.any([atLock.future, removal]);

    await expectWhole(enId, keys);
    expect(atLock.isCompleted, true,
        reason: 'the remove is waiting for the enrollment lock');
    gate.complete();
    await Future.wait([held, removal]);
    await etu.verifyKeyStoreState([enId], [enId], cleanedUp: true);
    await expectMovedTo(EnrollmentConstants.perEnrollmentDeleted, keys, values);
  });

  test(
      'The expiry sweep removes every expired enrollment in one listing of the '
      'keystore', () async {
    final _CountListings store = _CountListings(keyValueStore);
    useHooksOf(EnrollmentManager(store, alice));
    final List<String> enIds = (await etu.createEnrollments(n: 3)).$1;
    final Map<String, (List<String>, List<String>)> data = {
      for (final String enId in enIds)
        enId: await etu.createSomePerEnrollmentData(enId)
    };
    await etu.verifyKeyStoreState(enIds, [], cleanedUp: false);
    for (final String enId in enIds) {
      await setExpiry(enId, hourAgo);
    }
    final List<String> recordsRemoved = [];
    keyValueStore.postRemoveHooks.add((key, {required bool skipCommit}) async {
      if (enMgr.ekRegex.hasMatch(key)) recordsRemoved.add(key);
    });

    await atServer.runHousekeepingSweep();

    expect(store.listings, 1);
    await etu.verifyKeyStoreState(enIds, enIds, cleanedUp: true);
    for (final MapEntry(key: enId, value: (keys, values)) in data.entries) {
      await expectRemovedAsBySweep(enId, keys, values);
    }
    expect(recordsRemoved, unorderedEquals(enIds.map(enMgr.buildEnrollmentKey)),
        reason: 'each record\'s post-remove hooks run once');
  });

  test(
      'The expiry sweep leaves a live enrollment whose id an expired record of '
      'another name begins with', () async {
    final List<String> enIds = (await etu.createEnrollments(n: 2)).$1;
    final String live = enIds.first;
    final String expired = enIds.last;
    final (keys, _) = await etu.createSomePerEnrollmentData(live);
    final String other = '$live.wavi$alice';
    await keyValueStore.put(other, AtData()..data = 'value');
    final AtData record = (await keyValueStore.get(other))!;
    record.metaData!.expiresAt = hourAgo;
    await keyValueStore.restore(other, record);
    await setExpiry(expired, hourAgo);

    // NOTE the sweep lists expired keys in no fixed order, so the expired
    // enrollment's removal is asked for while the other record is stored.
    await expectLater(
        keyValueStore.remove(enMgr.buildEnrollmentKey(expired),
            skipCommit: true),
        throwsA(isA<KeyRemovalSettled>()));
    await atServer.runHousekeepingSweep();

    await expectWhole(live, keys);
    await etu.verifyKeyStoreState([expired], [expired], cleanedUp: true);
    expect(await keyValueStore.exists(other), false, reason: other);
  });

  test(
      'The keystore removes no enrollment record itself during the expiry '
      'sweep', () async {
    final String enId = (await etu.createEnrollments(n: 1)).$1.first;
    final (keys, _) = await etu.createSomePerEnrollmentData(enId);
    await setExpiry(enId, hourAgo);
    expireOnceHookAnswers(enMgr, enId);
    bool sweepReachedRecord = false;
    keyValueStore.preRemoveHooks.insert(0,
        (key, {required bool skipCommit}) async {
      sweepReachedRecord = true;
      await setExpiry(enId, hourAhead);
    });

    await atServer.runHousekeepingSweep();

    expect(sweepReachedRecord, true);
    await expectWhole(enId, keys);
    expect(await hasExpired(enId), true,
        reason: 'E\'s expiry passed again before the sweep ended');
  });

  test(
      'Removing a live enrollment record directly from the keystore is refused '
      'and removes nothing', () async {
    final List<String> enIds = (await etu.createEnrollments(n: 2)).$1;
    final String enId = enIds.first;
    final String expired = enIds.last;
    final (keys, _) = await etu.createSomePerEnrollmentData(enId);
    final (expiredKeys, _) = await etu.createSomePerEnrollmentData(expired);
    await setExpiry(expired, hourAgo);

    await expectLater(keyValueStore.remove(enMgr.buildEnrollmentKey(enId)),
        throwsA(isA<KeyRemovalSettled>()));

    await expectWhole(enId, keys);
    await expectWhole(expired, expiredKeys,
        reason: 'an expired enrollment waits for the expiry sweep');
  });

  test(
      'An owner\'s delete of an enrollment removes its record, its encryption '
      'keys and moves its data', () async {
    final String enId = (await etu.createEnrollments(n: 1)).$1.first;
    final (keys, values) = await etu.createSomePerEnrollmentData(enId);
    await expectWhole(enId, keys);

    await enMgr.remove(enId: enId);

    await etu.verifyKeyStoreState([enId], [enId], cleanedUp: true);
    await expectMovedTo(EnrollmentConstants.perEnrollmentDeleted, keys, values);
  });

  test(
      'Removing an enrollment whose record is not stored leaves its encryption '
      'keys and its data in place', () async {
    const String enId = 'no-such-enrollment';
    final String pek = enMgr.keyForPEK(enId);
    await keyValueStore.put(pek, AtData()..data = 'key', skipCommit: true);
    final (keys, _) = await etu.createSomePerEnrollmentData(enId);

    await enMgr.remove(enId: enId);

    expect(await keyValueStore.exists(pek), true, reason: pek);
    for (final String key in keys) {
      expect(await keyValueStore.exists(key), true, reason: key);
    }
  });

  group(
      'A cached copy of another atSign\'s record named as an enrollment '
      'record is', () {
    final String cached = 'cached:$alice:x.new.enrollments.__manage$bob';
    Future<List<String>> expiredKeys() async =>
        (await keyValueStore.getExpiredKeys()).toList();

    setUp(() async {
      await keyValueStore.put(cached, AtData()..data = 'copy',
          skipCommit: true);
    });

    test('removed by a remove of it', () async {
      await keyValueStore.remove(cached, skipCommit: true);

      expect(await keyValueStore.exists(cached), false);
    });

    test('removed by the expiry sweep once it has expired', () async {
      final AtData record = (await keyValueStore.get(cached))!;
      record.metaData!.expiresAt = hourAgo;
      await keyValueStore.restore(cached, record);
      expect(await expiredKeys(), contains(cached));

      await atServer.runHousekeepingSweep();

      expect(await keyValueStore.exists(cached), false);
      expect(await expiredKeys(), isEmpty);
    });

    test('not taken for an enrollment when expired enrollments are removed',
        () async {
      final AtData record = (await keyValueStore.get(cached))!;
      record.metaData!.expiresAt = hourAgo;
      await keyValueStore.restore(cached, record);
      final String expired = (await etu.createEnrollments(n: 1)).$1.first;
      await setExpiry(expired, hourAgo);
      final List<String> asked = [];
      keyValueStore.preRemoveHooks.insert(0,
          (key, {required bool skipCommit}) async {
        asked.add(key);
      });

      await expectLater(
          keyValueStore.remove(enMgr.buildEnrollmentKey(expired),
              skipCommit: true),
          throwsA(isA<KeyRemovalSettled>()));

      expect(asked, contains(enMgr.keyForPEK(expired)),
          reason: 'the expired enrollment is removed');
      expect(asked, isNot(contains(enMgr.keyForPEK('cached:$alice:x'))));
      expect(await keyValueStore.exists(cached), true);
    });
  });

  test(
      'A removal of an enrollment record named in another letter case and '
      'with a space is the manager\'s too', () async {
    final String enId = (await etu.createEnrollments(n: 1)).$1.first;
    final (keys, _) = await etu.createSomePerEnrollmentData(enId);

    await expectLater(
        keyValueStore.remove('${enMgr.buildEnrollmentKey(enId).toUpperCase()} ',
            skipCommit: true),
        throwsA(isA<KeyRemovalSettled>()));

    await expectWhole(enId, keys);
  });
}

/// Delegates to the store given, counting the listings of its keys.
class _CountListings extends FailingPutKeyStore {
  _CountListings(super.inner);

  int listings = 0;

  @override
  Future<Stream<String>> getKeys({String? regex}) {
    listings++;
    return super.getKeys(regex: regex);
  }
}

/// An [EnrollmentManager] over the shared store which completes
/// [nextLockRequest] when it is next asked to serialise a mutation.
class _LockSignallingManager extends EnrollmentManager {
  _LockSignallingManager() : super(keyValueStore, alice);

  Completer<void>? nextLockRequest;

  @override
  Future<T> serialiseMutation<T>(Future<T> Function() action) {
    final Future<T> result = super.serialiseMutation(action);
    nextLockRequest?.complete();
    nextLockRequest = null;
    return result;
  }
}

/// Delegates to the store given, running [before] ahead of the first read of
/// [hookedKey]'s metadata.
class _BeforeGetMeta extends FailingPutKeyStore {
  _BeforeGetMeta(super.inner, this.hookedKey, this.before);

  final String hookedKey;
  Future<void> Function()? before;

  @override
  Future<AtMetaData?> getMeta(String key) async {
    final Future<void> Function()? run = key == hookedKey ? before : null;
    if (run != null) {
      before = null;
      await run();
    }
    return super.getMeta(key);
  }
}

/// Delegates to [inner], except that the first removal of [parkKey] parks
/// once it has removed the key, until [release].
class _ParkAfterRemove extends Mock
    implements AtKeyValueStore<String, AtData, AtMetaData?> {
  _ParkAfterRemove(this.inner, this.parkKey);

  final AtKeyValueStore<String, AtData, AtMetaData?> inner;
  final String parkKey;
  final Completer<void> parked = Completer<void>();
  final Completer<void> _released = Completer<void>();

  void release() {
    if (!_released.isCompleted) _released.complete();
  }

  @override
  Future<int?> remove(String key,
      {bool skipCommit = false, DateTime? deletedAt}) async {
    final int? result =
        await inner.remove(key, skipCommit: skipCommit, deletedAt: deletedAt);
    if (key == parkKey && !parked.isCompleted) {
      parked.complete();
      await _released.future;
    }
    return result;
  }

  @override
  Future<AtData?> get(String key) => inner.get(key);

  @override
  Future<Stream<String>> getExpiredKeys() => inner.getExpiredKeys();

  @override
  Future<AtMetaData?> getMeta(String key) => inner.getMeta(key);

  /// How many times each key was written through this store.
  final Map<String, int> puts = {};

  @override
  Future<int?> put(String key, AtData value,
      {bool skipCommit = false, AtAssertedTimestamps? assertedTimestamps}) {
    puts[key] = (puts[key] ?? 0) + 1;
    return inner.put(key, value,
        skipCommit: skipCommit, assertedTimestamps: assertedTimestamps);
  }

  @override
  Future<bool> exists(String key) => inner.exists(key);

  @override
  Future<Stream<String>> getKeys({String? regex}) =>
      inner.getKeys(regex: regex);

  @override
  List<Future<void> Function(String key, {required bool skipCommit})>
      get preRemoveHooks => inner.preRemoveHooks;

  @override
  List<Future<void> Function(String key, {required bool skipCommit})>
      get postRemoveHooks => inner.postRemoveHooks;
}
