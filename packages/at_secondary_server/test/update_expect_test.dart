import 'dart:async';
import 'dart:convert';

import 'package:at_commons/at_commons.dart'
    show AppMetadata, Metadata, PublicKeyHash;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_persistence_secondary_server/hive.dart';
import 'package:at_persistence_secondary_server/sqlite.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/enroll/enrollment_manager.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'failing_put_key_store.dart';
import 'hold.dart';
import 'test_utils.dart';

const String phone = 'phone.wavi@alice';
const String lease = 'lease.wavi@alice';

/// The keystore, able to hold the next conditional put and the next removal
/// before the store sees them, and to run an action straight after a key's
/// metadata is read.
class ObservedStore extends FailingPutKeyStore implements ConditionalPut {
  final AtKeyValueStore<String, AtData, AtMetaData?> _store;
  Hold? _nextPutExpecting;
  Hold? _nextRemove;

  /// Runs once, after the next read of the metadata of its key.
  (String, Future<void> Function())? afterMetaRead;

  ObservedStore(this._store) : super(_store);

  /// Holds the next conditional put, released at the latest as the test ends.
  Hold holdNextPutExpecting() => _nextPutExpecting = _hold();

  /// Holds the next removal, released at the latest as the test ends.
  Hold holdNextRemove() => _nextRemove = _hold();

  Hold _hold() {
    final Hold hold = Hold();
    addTearDown(hold.release);
    return hold;
  }

  @override
  Future<int?> remove(String key,
      {bool skipCommit = false, DateTime? deletedAt}) async {
    final Hold? held = _nextRemove;
    _nextRemove = null;
    await held?.wait();
    return _store.remove(key, skipCommit: skipCommit, deletedAt: deletedAt);
  }

  @override
  Future<AtMetaData?> getMeta(String key) async {
    final AtMetaData? read = await _store.getMeta(key);
    if (afterMetaRead case (final String watched, final action)
        when watched == key) {
      afterMetaRead = null;
      await action();
    }
    return read;
  }

  @override
  Future<int?> putExpecting(String key, AtData value,
      {required int? version,
      bool skipCommit = false,
      AtAssertedTimestamps? assertedTimestamps}) async {
    final Hold? held = _nextPutExpecting;
    _nextPutExpecting = null;
    await held?.wait();
    return (_store as ConditionalPut).putExpecting(key, value,
        version: version,
        skipCommit: skipCommit,
        assertedTimestamps: assertedTimestamps);
  }
}

/// Catalogue: features/keys/update_expect.feature
void main() {
  /// The store the next test runs on; [onEachStore] sets it.
  AtPersistenceBackendId backend = AtPersistenceBackendId.hive;

  setUpAll(() async => await verbTestsSetUpAll());
  setUp(() async => await setUpAtSignBound(backend: backend));
  tearDown(() async => await verbTestsTearDown());

  /// Declares [body]'s tests once on each store.
  void onEachStore(void Function() body) {
    for (final AtPersistenceBackendId kind in AtPersistenceBackendId.values) {
      group('on ${kind.name}', () {
        setUpAll(() => backend = kind);
        tearDownAll(() => backend = AtPersistenceBackendId.hive);
        setUp(() => expect(
            keyValueStore,
            switch (kind) {
              AtPersistenceBackendId.hive => isA<HiveAtKeyValueStore>(),
              AtPersistenceBackendId.sqlite => isA<SqliteAtKeyValueStore>(),
            }));
        body();
      });
    }
  }

  /// Sends [command] on [client], or a new client of @alice's, and returns
  /// the first line of the answer.
  Future<String> answerTo(String command, [Connection? client]) async {
    final Connection connection = client ?? aliceClient();
    await send(command, connection);
    return connection.writes.last.split('\n').first;
  }

  final Matcher commitId = matches(RegExp(r'^data:\d+$'));
  final Matcher refused = startsWith('error:AT0036-');

  Future<Map<String, dynamic>> lookupAll(String key) async {
    final String answer = await answerTo('llookup:all:$key');
    expect(answer, startsWith('data:{'));
    return jsonDecode(answer.substring('data:'.length));
  }

  Future<void> expectStored(String key, String value,
      {required int version}) async {
    final Map<String, dynamic> record = await lookupAll(key);
    expect(record['data'], value, reason: 'value of $key');
    expect(record['metaData']['version'], version, reason: 'version of $key');
  }

  int? lastCommitId() => atCommitLog.lastCommittedSequenceNumber();

  Future<void> store(String command) async =>
      expect(await answerTo(command), startsWith('data:'), reason: command);

  /// Stores [value] under [key] as a record whose expiry has passed, which
  /// the atServer has not removed.
  Future<void> storeExpired(String key, String value,
      {bool immutable = false}) async {
    await keyValueStore.put(
        key,
        AtData()
          ..data = value
          ..metaData = (AtMetaData()
            ..ttl = 1000
            ..immutable = immutable
            ..encoding = 'base64'),
        assertedTimestamps: AtAssertedTimestamps(
            createdAt: DateTime.utc(2020, 1, 1),
            expiresAt: DateTime.utc(2020, 1, 2)));
    expect(await (await keyValueStore.getExpiredKeys()).toList(), [key]);
  }

  /// Moves the expiresAt of the live record under [key] into the past, by a
  /// write that takes no turn at the record.
  Future<void> expire(String key) async {
    final AtData stored = (await keyValueStore.get(key))!;
    final DateTime? expiresAt = stored.metaData!.expiresAt;
    expect(expiresAt == null || expiresAt.isAfter(DateTime.timestamp()), isTrue,
        reason: 'the record is live until now');
    stored.metaData!.expiresAt = DateTime.utc(2020, 1, 2);
    await keyValueStore.restore(key, stored);
  }

  /// Creates an approved enrollment with [namespaces] and returns a
  /// connection which is that enrollment.
  Future<Connection> enrolled(Map<String, String> namespaces) async {
    final String id =
        await createAndPersistAnEnrollment('app', 'device', namespaces);
    return Connection(InboundConnectionMetadata()
      ..isAuthenticated = true
      ..authType = AuthType.apkam
      ..enrollmentId = id);
  }

  /// Serves @alice through an [ObservedStore].
  ObservedStore observeStore() {
    final ObservedStore observed = ObservedStore(keyValueStore);
    keyValueStore = observed;
    serve(alice);
    return observed;
  }

  /// Completes when [held] is reached, failing if [operation] ends without
  /// reaching it.
  Future<void> reach(Hold held, Future<void> operation) async {
    await Future.any([held.reached, operation]);
    expect(held.isReached, isTrue, reason: 'the held point is reached');
  }

  /// Completes when [second] waits for its turn at the record [key], failing
  /// if it ends without waiting.
  Future<void> waitsForTurn(Future<void> second, String key) async {
    bool ended = false;
    unawaited(second.whenComplete(() => ended = true));
    while (!ended && notificationManager.recordLocks.usersOf(key) < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(ended, isFalse, reason: 'it waits for the change under way');
  }

  group('expect none stores a record that does not exist', () {
    group('Given no record under phone.wavi@alice', () {
      test('when an update expects none, then it is stored at version 0',
          () async {
        expect(await answerTo('update:expect:none:$phone 123'), commitId);

        await expectStored(phone, '123', version: 0);
      });
    });
  });

  group('expect none is refused when a record exists', () {
    group('Given a record at version 0', () {
      setUp(() => store('update:$phone 123'));

      test(
          'when an update expects none, then it is answered AT0036, the record is as it was and the connection stays open',
          () async {
        final Connection client = aliceClient();

        await send('update:expect:none:$phone 456', client);

        expect(client.closeCount, 0);
        expect(client.writes.single, startsWith('error:AT0036-'));
        expect(client.writes.single, endsWith('\n@alice@'));
        expect(await answerTo('llookup:$phone', client), 'data:123');
        await expectStored(phone, '123', version: 0);
      });
    });
  });

  /// The metadata an update takes from the record it replaces, or which the
  /// atServer derives from that.
  Map<String, Object?> carriable(AtMetaData metaData) => {
        'ttl': metaData.ttl,
        'ttb': metaData.ttb,
        'ttr': metaData.ttr,
        'ccd': metaData.isCascade,
        'expiresAt': metaData.expiresAt,
        'availableAt': metaData.availableAt,
        'refreshAt': metaData.refreshAt,
        'dataSignature': metaData.dataSignature,
        'sharedKeyEnc': metaData.sharedKeyEnc,
        'pubKeyCS': metaData.pubKeyCS,
        'pubKeyHash': metaData.pubKeyHash,
        'encoding': metaData.encoding,
        'encKeyName': metaData.encKeyName,
        'encAlgo': metaData.encAlgo,
        'ivNonce': metaData.ivNonce,
        'skeEncKeyName': metaData.skeEncKeyName,
        'skeEncAlgo': metaData.skeEncAlgo,
        'appMetadata': metaData.appMetadata,
      };

  /// Stores '123' under [phone] with every field of [carriable] set.
  Future<void> storeWithAllMetadata() async {
    await keyValueStore.put(
        phone,
        AtData()
          ..data = '123'
          ..metaData = (AtMetaData()
            ..ttl = 600000
            ..ttb = 1
            ..ttr = 10
            ..isCascade = true
            ..dataSignature = 'signature'
            ..sharedKeyEnc = 'shared key'
            ..pubKeyCS = 'checksum'
            ..pubKeyHash = PublicKeyHash('hash', 'sha256')
            ..encoding = 'base64'
            ..encKeyName = 'key name'
            ..encAlgo = 'algorithm'
            ..ivNonce = 'nonce'
            ..skeEncKeyName = 'ske key name'
            ..skeEncAlgo = 'ske algorithm'
            ..appMetadata =
                AppMetadata(providerId: 'p', additional: {'note': 'old'})));
    final AtMetaData stored = (await keyValueStore.get(phone))!.metaData!;
    expect(
        carriable(stored).entries.where((e) => e.value == null).map((e) => e.key),
        isEmpty,
        reason: 'precondition: every such field is set');
  }

  /// Expects the record under [phone] to hold [value] at version 0, with no
  /// field of [carriable] set.
  Future<void> expectNothingCarried(String value) async {
    final AtData stored = (await keyValueStore.get(phone))!;
    expect(stored.data, value);
    expect(stored.metaData!.version, 0);
    expect(
        {
          for (final MapEntry(key: field, value: carried)
              in carriable(stored.metaData!).entries)
            if (carried != null) field: carried
        },
        isEmpty);
  }

  group('expect none takes nothing from a record it replaces', () {
    group('Given a record that expires after an update of it has read it', () {
      setUp(() => storeWithAllMetadata());

      for (final (String what, String metadata) in [
        ('names no metadata', ''),
        ('sends ccd alone', 'ccd:true:'),
      ]) {
        test(
            'when that update expects none and $what, then it is stored, live and carries nothing of the expired record',
            () async {
          final ObservedStore observed = observeStore();
          final Hold held = observed.holdNextPutExpecting();
          final Connection client = aliceClient();

          final Future<void> update =
              send('update:expect:none:$metadata$phone 456', client);
          await reach(held, update);
          await expire(phone);
          held.release();
          await update;

          expect(client.writes.single.split('\n').first, commitId);
          expect(await answerTo('llookup:$phone'), 'data:456');
          await expectNothingCarried('456');
        });
      }
    });
  });

  group('expect a version stores the update when the record is at that version',
      () {
    group('Given a record at version 0', () {
      setUp(() => store('update:$phone 123'));

      test('when an update expects version 0, then it is stored at version 1',
          () async {
        expect(await answerTo('update:expect:0:$phone 456'), commitId);

        await expectStored(phone, '456', version: 1);
      });
    });
  });

  group('expect a version is refused when the record has moved on', () {
    group('Given a record at version 1', () {
      setUp(() async {
        await store('update:$phone 123');
        await store('update:$phone 456');
      });

      test(
          'when an update expects version 0, then it is refused and the record is as it was',
          () async {
        expect(await answerTo('update:expect:0:$phone 789'), refused);

        await expectStored(phone, '456', version: 1);
      });
    });
  });

  group('expect a version is refused when no record exists', () {
    group('Given no record under phone.wavi@alice', () {
      test(
          'when an update expects version 0, then it is refused and no record is stored',
          () async {
        expect(await answerTo('update:expect:0:$phone 123'), refused);

        expect(await keyValueStore.exists(phone), isFalse);
      });
    });
  });

  group('a refused update leaves nothing for a sync to fetch', () {
    group('Given a record at version 1 and the latest commit id', () {
      late int? before;
      late int? latest;

      setUp(() async {
        await store('update:$phone 123');
        before = lastCommitId();
        await store('update:$phone 456');
        latest = lastCommitId();
      });

      Future<List<dynamic>> syncFrom(int? id) async {
        final String answer = await answerTo('sync:from:$id:limit:10');
        return jsonDecode(answer.substring('data:'.length));
      }

      test(
          'when an update expecting version 0 is refused, then there is no new commit entry to sync',
          () async {
        expect(await answerTo('update:expect:0:$phone 789'), refused);

        expect(lastCommitId(), latest);
        expect(await syncFrom(latest), isEmpty);
        expect((await syncFrom(before)).map((e) => e['atKey']), [phone],
            reason: 'a sync from before the last stored update returns it');
      });
    });
  });

  group('a change to the metadata alone moves the version', () {
    group('Given a record whose metadata alone has since been written', () {
      setUp(() async {
        await store('update:$phone 123');
        await store('update:meta:$phone:ttr:10');
      });

      test(
          'when an update expects version 0, then it is refused and the record is at version 1',
          () async {
        expect(await answerTo('update:expect:0:$phone 456'), refused);

        await expectStored(phone, '123', version: 1);
      });
    });
  });

  group('an update with expect takes the metadata an update without it takes',
      () {
    const String key = 'public:__nskey.wavi@alice';

    group('Given a record at version 2', () {
      setUp(() async {
        for (final String value in ['a', 'b', 'c']) {
          await store('update:$key $value');
        }
        await expectStored(key, 'c', version: 2);
      });

      test(
          'when an update carries nc, ttr and uAt with expect, then all are honoured',
          () async {
        expect(
            await answerTo('update:nc:expect:2:ttr:10:'
                'uAt:2026-12-01T00:00:00.000Z:$key abc'),
            'data:-1');

        final Map<String, dynamic> record = await lookupAll(key);
        expect(record['data'], 'abc');
        expect(record['metaData']['version'], 3);
        expect(record['metaData']['ttr'], 10);
        expect(DateTime.parse(record['metaData']['updatedAt']),
            DateTime.utc(2026, 12, 1));
      });
    });

    onEachStore(() {
      group('Given a stored record with every metadata field an update can set',
          () {
        final AppMetadata appMetadata =
            AppMetadata(providerId: 'p', additional: {'note': 'old'});
        final DateTime assertedUpdatedAt = DateTime.utc(2026, 1, 2);
        // NOTE immutable is false: an immutable record takes no update.
        final Map<String, Object?> stored = {
          'ttl': 600000,
          'ttb': 1,
          'ttr': 10,
          'ccd': true,
          'createdAt': DateTime.utc(2026, 1, 1),
          'expiresAt': DateTime.utc(2099, 1, 1),
          'availableAt': DateTime.utc(2026, 1, 3),
          'dataSignature': 'signature',
          'isBinary': true,
          'isEncrypted': true,
          'sharedKeyEnc': 'sharedkey',
          'pubKeyCS': 'checksum',
          'pubKeyHash': PublicKeyHash('hash', 'sha256').toJson(),
          'encoding': 'base64',
          'encKeyName': 'keyname',
          'encAlgo': 'algorithm',
          'ivNonce': 'nonce',
          'skeEncKeyName': 'skekeyname',
          'skeEncAlgo': 'skealgorithm',
          'immutable': false,
          'appMetadata': appMetadata.toJson(),
        };

        /// [stored], but for the two flags an update sets to false when it
        /// does not name them.
        final Map<String, Object?> afterUpdate = {
          ...stored,
          'isBinary': false,
          'isEncrypted': false,
        };

        Map<String, Object?> statable(AtMetaData metaData) => {
              'ttl': metaData.ttl,
              'ttb': metaData.ttb,
              'ttr': metaData.ttr,
              'ccd': metaData.isCascade,
              'createdAt': metaData.createdAt?.toUtc(),
              'expiresAt': metaData.expiresAt?.toUtc(),
              'availableAt': metaData.availableAt?.toUtc(),
              'dataSignature': metaData.dataSignature,
              'isBinary': metaData.isBinary,
              'isEncrypted': metaData.isEncrypted,
              'sharedKeyEnc': metaData.sharedKeyEnc,
              'pubKeyCS': metaData.pubKeyCS,
              'pubKeyHash': metaData.pubKeyHash?.toJson(),
              'encoding': metaData.encoding,
              'encKeyName': metaData.encKeyName,
              'encAlgo': metaData.encAlgo,
              'ivNonce': metaData.ivNonce,
              'skeEncKeyName': metaData.skeEncKeyName,
              'skeEncAlgo': metaData.skeEncAlgo,
              'immutable': metaData.immutable,
              'appMetadata': metaData.appMetadata?.toJson(),
            };

        late int version;

        setUp(() async {
          await store('update:ttl:600000:ttb:1:ttr:10:ccd:true'
              ':cAt:2026-01-01T00:00:00.000Z'
              ':uAt:2026-01-02T00:00:00.000Z'
              ':eAt:2099-01-01T00:00:00.000Z'
              ':aAt:2026-01-03T00:00:00.000Z'
              ':dataSignature:signature:isBinary:true:isEncrypted:true'
              ':sharedKeyEnc:sharedkey:pubKeyCS:checksum'
              ':pubKeyHash:hash:hashingAlgo:sha256:encoding:base64'
              ':encKeyName:keyname:encAlgo:algorithm:ivNonce:nonce'
              ':skeEncKeyName:skekeyname:skeEncAlgo:skealgorithm'
              ':immutable:false'
              ':appMetadata:${Metadata.encodeAppMetadata(appMetadata)}'
              ':$phone 123');
          final AtMetaData metaData =
              (await keyValueStore.get(phone))!.metaData!;
          expect(statable(metaData), stored, reason: 'precondition');
          expect(metaData.updatedAt!.toUtc(), assertedUpdatedAt,
              reason: 'precondition');
          version = metaData.version!;
        });

        Future<void> expectOnlyValueNamed(String command) async {
          expect(await answerTo(command), commitId, reason: command);

          final AtData record = (await keyValueStore.get(phone))!;
          expect(record.data, '456');
          expect(record.metaData!.version, version + 1);
          expect(statable(record.metaData!), afterUpdate);
          expect(record.metaData!.updatedAt!.isAfter(assertedUpdatedAt), isTrue,
              reason: 'updatedAt is the time of this update');
        }

        test(
            'when update:expect with its version names only a value, then its metadata is left as an update without expect leaves it',
            () => expectOnlyValueNamed('update:expect:$version:$phone 456'));

        test(
            'when an update without expect names only a value, then every field is kept but isBinary and isEncrypted, which become false',
            () => expectOnlyValueNamed('update:$phone 456'));
      });
    });
  });

  group('a record that is removed and stored again starts at version 0', () {
    group('Given a record deleted and then stored again', () {
      setUp(() async {
        await store('update:$phone 123');
        await store('delete:$phone');
        await store('update:$phone 999');
      });

      test('when an update expects version 0, then it is stored at version 1',
          () async {
        expect(await answerTo('update:expect:0:$phone 456'), commitId);

        await expectStored(phone, '456', version: 1);
      });
    });
  });

  group('a record whose expiry has passed counts as no record', () {
    group('Given an expired record still stored', () {
      setUp(() => storeExpired(lease, 'alice'));

      test('when an update expects none, then it is stored at version 0',
          () async {
        expect(await answerTo('update:expect:none:ttl:30000:$lease bob'),
            commitId);

        await expectStored(lease, 'bob', version: 0);
      });

      test(
          'when an update expecting none names no metadata, then it inherits nothing from the expired record',
          () async {
        expect(await answerTo('update:expect:none:$lease bob'), commitId);

        final Map<String, dynamic> metaData =
            (await lookupAll(lease))['metaData'];
        expect(metaData['version'], 0);
        expect(metaData['ttl'], isNull);
        expect(metaData['expiresAt'], isNull);
        expect(metaData['encoding'], isNull);
        expect(DateTime.parse(metaData['createdAt']).year, isNot(2020));
      });
    });

    group('Given an expired immutable record still stored', () {
      setUp(() => storeExpired(lease, 'alice', immutable: true));

      test('when an update expects none, then it is stored at version 0',
          () async {
        expect(await answerTo('update:expect:none:$lease bob'), commitId);

        await expectStored(lease, 'bob', version: 0);
      });
    });

    group(
        'Given an expired immutable _apsk record of an enrollment, with appMetadata',
        () {
      late Connection client;
      late String key;

      setUp(() async {
        client = await enrolled({'wavi': 'rw'});
        key = 'public:_apsk.'
            '${client.metadata.enrollmentId}'
            '.a.__e@alice';
        await keyValueStore.put(
            key,
            AtData()
              ..data = 'old'
              ..metaData = (AtMetaData()
                ..ttl = 1000
                ..immutable = true
                ..appMetadata =
                    AppMetadata(providerId: 'p', additional: {'note': 'old'})),
            assertedTimestamps:
                AtAssertedTimestamps(expiresAt: DateTime.utc(2020, 1, 2)));
      });

      test(
          'when the enrollment updates it expecting none, then it is stored with no appMetadata',
          () async {
        expect(await answerTo('update:expect:none:$key new', client),
            startsWith('data:'));

        final AtData stored = (await keyValueStore.get(key))!;
        expect(stored.data, 'new');
        expect(stored.metaData!.version, 0);
        expect(stored.metaData!.appMetadata, isNull);
      });
    });

    onEachStore(() {
      group(
          'Given an expired record, and a live one stored after an update has read it',
          () {
        test(
            'when that update expects none, then it is refused and the live record is kept',
            () async {
          await storeExpired(lease, 'alice');
          final ObservedStore observed = observeStore();
          observed.afterMetaRead =
              (lease, () => observed.create(lease, AtData()..data = 'carol'));

          expect(await answerTo('update:expect:none:$lease bob'), refused);

          await expectStored(lease, 'carol', version: 0);
        });
      });
    });
  });

  group('a version is not expected of a record whose expiry has passed', () {
    group('Given an expired record at version 0 still stored', () {
      setUp(() => storeExpired(lease, 'alice'));

      test(
          'when an update expects version 0, then it is refused and the expired record is left as it was',
          () async {
        expect(
            await answerTo('update:expect:0:ttl:30000:$lease carol'), refused);

        final AtData stored = (await keyValueStore.get(lease))!;
        expect(stored.data, 'alice');
        expect(stored.metaData!.version, 0);
        expect(stored.metaData!.expiresAt!.toUtc(), DateTime.utc(2020, 1, 2));
      });
    });

    onEachStore(() {
      group(
          'Given a record that expires after an update of it has been checked',
          () {
        test(
            'when the expired-keys pass removes it before the store write, then the update is refused and no record is stored',
            () async {
          await store('update:ttl:600000:$lease alice');
          final ObservedStore observed = observeStore();
          final Hold held = observed.holdNextPutExpecting();
          final Connection client = aliceClient();

          final Future<void> update =
              send('update:expect:0:$lease carol', client);
          await reach(held, update);
          await expire(lease);
          expect(await keyValueStore.deleteExpiredKeys(), isTrue);
          expect(await keyValueStore.exists(lease), isFalse,
              reason: 'the pass has removed the record');
          held.release();
          await update;

          expect(client.writes.single, refused);
          expect(await keyValueStore.exists(lease), isFalse);
        });
      });

      group(
          'Given an expired record that the expired-keys pass has listed and not yet removed',
          () {
        test(
            'when an update expecting none is stored first, then the pass leaves the new record',
            () async {
          await storeExpired(lease, 'alice');
          final Hold held = Hold();
          addTearDown(held.release);
          keyValueStore.preRemoveHooks
              .add((k, {required bool skipCommit}) async {
            if (k == lease && !held.isReached) await held.wait();
          });

          final Future<void> pass = atServer.runHousekeepingSweep();
          await reach(held, pass);
          expect(await answerTo('update:expect:none:$lease bob'), commitId);
          held.release();
          await pass;

          await expectStored(lease, 'bob', version: 0);
        });
      });
    });
  });

  group('a record that is not yet available counts as a record', () {
    group('Given a record with a ttb that has not passed', () {
      setUp(() => store('update:ttb:60000:$phone 123'));

      test('when an update expects none, then it is refused', () async {
        expect(await answerTo('update:expect:none:$phone 456'), refused);

        expect((await keyValueStore.get(phone))!.data, '123');
      });
    });
  });

  group(
      'expect none for a key that holds an immutable record is refused as any update of it is',
      () {
    group('Given an immutable record that has not expired', () {
      const String lock = 'lock.wavi@alice';
      setUp(() => store('update:ttl:60000:immutable:true:$lock mine'));

      test('when an update expects none, then it is answered AT0032', () async {
        final String answer = await answerTo('update:expect:none:$lock other');

        expect(answer, startsWith('error:AT0032-'));
        expect(answer, await answerTo('update:$lock other'));
        await expectStored(lock, 'mine', version: 0);
      });
    });
  });

  group(
      'a client without write access to the key is refused as an update without expect is',
      () {
    for (final (bool exists, String command) in [
      (false, 'update:expect:none:$phone 123'),
      (true, 'update:expect:none:$phone 123'),
      (true, 'update:expect:0:$phone 123'),
      (true, 'update:expect:7:$phone 123'),
    ]) {
      group(
          'Given an enrollment with no write access to wavi, and '
          '${exists ? 'a record at version 0' : 'no record'}', () {
        late Connection client;

        setUp(() async {
          if (exists) await store('update:$phone old');
          client = await enrolled({'buzz': 'rw'});
        });

        test(
            'when it sends $command, then it is answered as an update without expect is',
            () async {
          final int? before = lastCommitId();

          final String answer = await answerTo(command, client);

          expect(answer, startsWith('error:AT0009-'));
          expect(answer, await answerTo('update:$phone 123', client));
          expect(lastCommitId(), before);
          if (exists) {
            await expectStored(phone, 'old', version: 0);
          } else {
            expect(await keyValueStore.exists(phone), isFalse);
          }
        });
      });
    }
  });

  group('a refused update of a shared record notifies nobody', () {
    const String shared = '@bob:phone.wavi@alice';

    group('Given a shared record at version 1', () {
      setUp(() async {
        await store('update:$shared 123');
        await store('update:$shared 456');
      });

      test(
          'when an update expects version 0, then the record is left as it was and nothing is committed or queued for @bob',
          () async {
        final int? before = lastCommitId();
        final int queued = (await sentTo('@bob')).length;

        expect(await answerTo('update:expect:0:$shared 789'), refused);

        await expectStored(shared, '456', version: 1);
        expect(lastCommitId(), before);
        expect((await sentTo('@bob')).length, queued);
      });

      test('when an update expects version 1, then @bob is notified', () async {
        final int queued = (await sentTo('@bob')).length;

        expect(await answerTo('update:expect:1:$shared 789'), commitId);

        expect((await sentTo('@bob')).length, queued + 1);
      });
    });
  });

  for (final (String scenario, String expected, bool exists, int version) in [
    (
      'of two updates that expect the same version, one is stored',
      '0',
      true,
      1
    ),
    ('of two updates that expect none, one is stored', 'none', false, 0),
  ]) {
    group(scenario, () {
      onEachStore(() {
        group('Given ${exists ? 'a record at version 0' : 'no record'}', () {
          setUp(() async {
            if (exists) await store('update:$phone 123');
          });

          test(
              'when a second update arrives while the first is held before its store write, '
              'then the first is stored and the second is refused', () async {
            final Hold held = observeStore().holdNextPutExpecting();
            final Connection first = aliceClient();
            final Connection second = aliceClient();

            final Future<void> a =
                send('update:expect:$expected:$phone A', first);
            await reach(held, a);
            final Future<void> b =
                send('update:expect:$expected:$phone B', second);
            await waitsForTurn(b, phone);
            held.release();
            await a;
            await b;

            expect(first.writes.single.split('\n').first, commitId);
            expect(second.writes.single, refused);
            await expectStored(phone, 'A', version: version);
          });

          test(
              'when another write of the record is stored without a turn while the update is held before its store write, '
              'then the update is refused and the other write is kept', () async {
            final ObservedStore observed = observeStore();
            final Hold held = observed.holdNextPutExpecting();
            final Connection first = aliceClient();

            final Future<void> a =
                send('update:expect:$expected:$phone A', first);
            await reach(held, a);
            await observed.put(phone, AtData()..data = 'B');
            held.release();
            await a;

            expect(first.writes.single, refused);
            await expectStored(phone, 'B', version: version);
          });
        });
      });
    });
  }

  group(
      'an update that expects a version and a delete sent at the same time leave no record',
      () {
    onEachStore(() {
      group('Given a record at version 0', () {
        late Connection updating;
        late Connection deleting;

        setUp(() async {
          await store('update:$phone 123');
          updating = aliceClient();
          deleting = aliceClient();
        });

        Future<void> expectNoRecord() async {
          expect(await keyValueStore.exists(phone), isFalse);
          expect(atCommitLog.getLatestCommitEntry(phone)!.operation,
              CommitOp.DELETE);
        }

        test(
            'when the update arrives while the delete is held before its store removal, then the update is refused and no record is stored',
            () async {
          final Hold held = observeStore().holdNextRemove();

          final Future<void> delete = send('delete:$phone', deleting);
          await reach(held, delete);
          final Future<void> update =
              send('update:expect:0:$phone 456', updating);
          await waitsForTurn(update, phone);
          held.release();
          await delete;
          await update;

          expect(deleting.writes.single, startsWith('data:'));
          expect(updating.writes.single, refused);
          await expectNoRecord();
        });

        test(
            'when the delete arrives while the update is held before its store write, then the update is stored and then deleted',
            () async {
          final Hold held = observeStore().holdNextPutExpecting();

          final Future<void> update =
              send('update:expect:0:$phone 456', updating);
          await reach(held, update);
          final Future<void> delete = send('delete:$phone', deleting);
          await waitsForTurn(delete, phone);
          held.release();
          await update;
          await delete;

          expect(updating.writes.single.split('\n').first, commitId);
          expect(deleting.writes.single, startsWith('data:'));
          await expectNoRecord();
        });

        test(
            'when the record is removed without a turn while the update is held before its store write, then the update is refused and no record is stored',
            () async {
          final ObservedStore observed = observeStore();
          final Hold held = observed.holdNextPutExpecting();

          final Future<void> update =
              send('update:expect:0:$phone 456', updating);
          await reach(held, update);
          await observed.remove(phone);
          held.release();
          await update;

          expect(updating.writes.single, refused);
          await expectNoRecord();
        });
      });
    });
  });

  group('an update sent again after it was stored is refused', () {
    group('Given an update expecting version 0 that was stored', () {
      setUp(() async {
        await store('update:$phone 123');
        await store('update:expect:0:$phone 456');
      });

      test('when it is sent again, then it is refused', () async {
        expect(await answerTo('update:expect:0:$phone 456'), refused);

        await expectStored(phone, '456', version: 1);
      });
    });
  });

  group('Given a record with a ttr', () {
    setUp(() => store('update:ttr:10:$phone 123'));

    test(
        'when an update expecting none sends ccd alone, then it is refused AT0036, the record is as it was and the connection stays open',
        () async {
      final Connection client = aliceClient();

      await send('update:expect:none:ccd:true:$phone 456', client);

      expect(client.writes.single, startsWith('error:AT0036-'));
      expect(client.closeCount, 0);
      await expectStored(phone, '123', version: 0);
      expect((await keyValueStore.get(phone))!.metaData!.isCascade, isFalse);
    });
  });

  group('a refused update is an error entry in a batch', () {
    group('Given a record at version 1', () {
      setUp(() async {
        await store('update:$phone 123');
        await store('update:$phone 456');
      });

      test(
          'when a batch holds an update expecting version 0 and a llookup, then the first entry is AT0036 and the second is answered',
          () async {
        final Connection client = aliceClient();

        await send(
            'batch:[{"id":1,"command":"update:expect:0:$phone 789"},'
            '{"id":2,"command":"llookup:$phone"}]',
            client);

        final List<dynamic> entries = jsonDecode(
            client.writes.single.substring('data:'.length).split('\n').first);
        expect(entries[0]['id'], 1);
        expect(entries[0]['response']['error_code'], 'AT0036');
        expect(entries[0]['response']['error_message'],
            'Update expectation not met');
        expect(entries[1]['id'], 2);
        expect(entries[1]['response']['data'], '456');
        expect(client.closeCount, 0);
      });
    });
  });

  group('the atServer lists the capability', () {
    group('Given a client of @alice', () {
      test('when it sends info, then the features list holds update.expect',
          () async {
        final String answer = await answerTo('info');

        final List<dynamic> features =
            jsonDecode(answer.substring('data:'.length))['features'];
        // NOTE the name and status as they travel.
        expect(
            features
                .where((f) => f['name'] == 'update.expect')
                .single['status'],
            'GA');
      });
    });
  });

  group('expect and none are read in either letter case', () {
    group('Given no record under phone.wavi@alice', () {
      for (final String command in [
        'update:EXPECT:NONE:$phone 123',
        'update:Expect:None:$phone 123',
      ]) {
        test('when it sends $command, then it is stored', () async {
          expect(await answerTo(command), commitId);

          await expectStored(phone, '123', version: 0);
        });
      }
    });
  });

  group('an expect the grammar does not allow is a syntax error', () {
    group('Given no record under phone.wavi@alice', () {
      for (final String command in [
        'update:expect:latest:$phone 123',
        'update:expect::$phone 123',
        'update:expect:-1:$phone 123',
        'update:expect:1.5:$phone 123',
        'update:expect:01:$phone 123',
        'update:expect:1234567890123456:$phone 1',
        'update:ttl:1000:expect:none:$phone 123',
        'update:expect:none:json:{"key":"phone.wavi"}',
        'update:expect:none:privatekey:at_pkam_publickey abc',
      ]) {
        test('when it sends $command, then it is AT0003 and nothing is stored',
            () async {
          final List<Object?> before = await footprint();
          final Connection client = aliceClient();

          await send(command, client);

          expect(client.writes.single, startsWith('error:AT0003-'));
          expect(client.closeCount, 0);
          expect(await footprint(), before);
        });
      }
    });

    group('Given a primary enrollment with a pkam key', () {
      setUp(
          () => enMgr.serialiseMutation(() => enMgr.mintPrimary('a pkam key')));

      for (final String command in [
        'update:expect:none:privatekey:at_pkam_publickey abc',
        'update:expect:0:privatekey:at_pkam_publickey abc',
        'update:expect:none:ttl:1000:privatekey:at_pkam_publickey abc',
        'update:expect:none:PRIVATEKEY:AT_PKAM_PUBLICKEY abc',
      ]) {
        test(
            'when it sends $command, then it is AT0003 and the primary enrollment keeps its key',
            () async {
          final List<Object?> before = await footprint();

          final String answer = await answerTo(command);

          expect(answer, startsWith('error:AT0003-'));
          expect(await footprint(), before);
          expect((await enMgr.getEnrollmentById('primary')).apkamPublicKey,
              'a pkam key');
        });
      }
    });
  });

  /// Sends `update:$rest` with `expect:$expected:` and then without it, each
  /// on a connection of [client]'s enrollment in the inbound pool, and expects
  /// both answered alike with [code] and closed [closes] times. [interpose]
  /// sets up what happens during each, and [restore] undoes it between the two.
  Future<void> expectRefusedAlike(
      Connection client, String expected, String rest, String code,
      {int closes = 0,
      void Function()? interpose,
      Future<void> Function()? restore}) async {
    Connection pooled() {
      final Connection connection = Connection(client.metadata);
      atServer.inboundConnectionManager.pool.add(connection);
      return connection;
    }

    final Connection expecting = pooled();
    interpose?.call();
    final String withExpect =
        await answerTo('update:expect:$expected:$rest', expecting);
    await restore?.call();
    final Connection plain = pooled();
    interpose?.call();
    final String without = await answerTo('update:$rest', plain);

    expect(without, startsWith('error:$code-'));
    expect(withExpect, without);
    expect(expecting.closeCount, closes);
    expect(plain.closeCount, closes);
  }

  group('an update refused for another reason is refused for that reason', () {
    late Connection client;
    late String enrollmentId;
    late String apsk;

    setUp(() async {
      client = await enrolled({'wavi': 'rw'});
      enrollmentId = client.metadata.enrollmentId!;
      apsk = 'public:_apsk.$enrollmentId.a.__e@alice';
    });

    String listed(String kid, String pub) =>
        jsonEncode({'kid': kid, 'alg': 'rsa2048', 'pub': pub});

    group(
        'Given an enrollment with no _apsk record stored, and an _apsk value with a malformed entry',
        () {
      test(
          'when it carries an expect that does not hold, then it is refused as it is without expect',
          () async {
        expect(await keyValueStore.exists(apsk), isFalse,
            reason: 'precondition');

        await expectRefusedAlike(
            client, '0', '$apsk {"keys":[{"kid":"k"}]}', 'AT0022');
      });
    });

    group(
        'Given an enrollment with no _apsk record stored, and an _apsk value listing the authentication key beside another',
        () {
      test(
          'when it carries an expect that does not hold, then it is refused as it is without expect',
          () async {
        expect(await keyValueStore.exists(apsk), isFalse,
            reason: 'precondition');
        final String value = '{"keys":[${listed('a', 'testPublicKeyValue')},'
            '${listed('b', 'other')}]}';

        await expectRefusedAlike(client, '0', '$apsk $value', 'AT0022');
      });
    });

    group('Given an _apsk record with a link, and a value over the limit', () {
      test(
          'when it carries an expect that does not hold, then it is refused as it is without expect',
          () async {
        final String key = listed('a', 'AAAA');
        await keyValueStore.put(
            apsk,
            AtData()
              ..data = '{"keys":[$key]}'
              ..metaData = (AtMetaData()
                ..appMetadata = AppMetadata(providerId: 'legacy', additional: {
                  'apskLinks': {
                    'a': {'payload': jsonDecode(key)}
                  }
                })));
        final String value =
            '{"keys":[$key],"padding":"${'x' * EnrollmentManager.maxRecordBytes}"}';

        await expectRefusedAlike(client, '7', '$apsk $value', 'AT0022');
      });
    });

    group('Given a key longer, once Hive encodes it, than a new key may be', () {
      test(
          'when it carries an expect that does not hold, then it is refused and the connection treated as without expect',
          () async {
        final String key = '${'😀' * 70}.wavi@alice';
        final Connection plain = aliceClient();
        final Connection expecting = aliceClient();

        await send('update:$key 123', plain);
        await send('update:expect:0:$key 123', expecting);

        expect(plain.writes.single, startsWith('error:AT0002-'));
        expect(plain.closeCount, 1);
        expect(expecting.writes, plain.writes);
        expect(expecting.closeCount, plain.closeCount);
      });
    });

    onEachStore(() {
      group('Given no record under a key longer than a new key may be', () {
        test(
            'when it carries an expect that does not hold, then it is refused as it is without expect',
            () async {
          final String key = '${'a' * 251}.wavi@alice';

          await expectRefusedAlike(client, '0', '$key 123', 'AT0016');
        });
      });
    });
  });

  group('Given an enrollment that advertises a namespace key', () {
    const String advertisement = 'public:__nskey.wavi@alice';
    late Connection client;
    late String enrollmentId;

    setUp(() async {
      client = await enrolled({'wavi': 'rw'});
      enrollmentId = client.metadata.enrollmentId!;
    });

    Future<void> manage(String operation) async => expect(
        await answerTo('enroll:$operation:{"enrollmentId":"$enrollmentId"}'),
        startsWith('data:'),
        reason: operation);

    test(
        "an advertisement whose enrollment is revoked while the handler has it is refused with AT0009, with expect as without it",
        () async {
      final ObservedStore observed = observeStore();

      await expectRefusedAlike(client, '0', '$advertisement abc', 'AT0009',
          closes: 1,
          interpose: () => observed.afterMetaRead =
              (advertisement, () => manage('revoke')),
          restore: () => manage('unrevoke'));
    });

    test(
        "an advertisement whose enrollment is revoked and deleted while the handler has it is refused with AT0009, with expect as without it",
        () async {
      final String record = enMgr.buildEnrollmentKey(enrollmentId);
      final AtData approved = (await keyValueStore.get(record))!;
      final ObservedStore observed = observeStore();

      await expectRefusedAlike(client, '0', '$advertisement abc', 'AT0009',
          closes: 1,
          interpose: () => observed.afterMetaRead = (
                advertisement,
                () async {
                  await manage('revoke');
                  await manage('delete');
                }
              ),
          restore: () => observed.put(record, approved, skipCommit: true));
    });
  });

  group('Given an enrollment that writes a namespace-key advertisement', () {
    const String key = 'public:__nskey.wavi@alice';
    late Connection client;

    setUp(() async => client = await enrolled({'wavi': 'rw'}));

    Future<bool> isKeyHolder() async =>
        (await enMgr.getEnrollmentById(client.metadata.enrollmentId!))
            .keyHolder;

    test(
        'when its expectation does not hold, then the enrollment is marked keyHolder as it is by a refused plain write',
        () async {
      expect(await isKeyHolder(), isFalse, reason: 'precondition');

      expect(await answerTo('update:expect:0:$key abc', client), refused);

      expect(await isKeyHolder(), isTrue);
      expect(await keyValueStore.exists(key), isFalse);

      // NOTE the store refuses this advertisement: its encoded key is too long.
      final String tooLong = 'public:__nskey.${'😀' * 70}@alice';
      final Connection plain = await enrolled({'*': 'rw'});
      final String enrollmentId = plain.metadata.enrollmentId!;

      expect(await answerTo('update:$tooLong abc', plain),
          startsWith('error:AT0002-'));

      expect((await enMgr.getEnrollmentById(enrollmentId)).keyHolder, isTrue);
      expect(await keyValueStore.exists(tooLong), isFalse);
    });

    test(
        'when its update:expect is stored, then the enrollment is marked keyHolder',
        () async {
      expect(await answerTo('update:expect:none:$key abc', client), commitId);

      expect(await isKeyHolder(), isTrue);
    });
  });
}
