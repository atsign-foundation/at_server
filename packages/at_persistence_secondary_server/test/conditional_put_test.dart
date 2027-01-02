import 'dart:async';
import 'dart:io';

import 'package:at_commons/at_commons.dart' show AppMetadata, PublicKeyHash;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_persistence_secondary_server/src/impl/expectation.dart';
import 'package:test/test.dart';

import 'keystore_harness.dart';

/// Starts [operation] in the root zone, completing with what it answers or
/// throws.
Future<Object?> startInRoot(Future<Object?> Function() operation) =>
    Zone.root.run(() => operation()
        .then<Object?>((answer) => answer, onError: (Object e) => e));

/// A record with every metadata field set which does not refuse a write.
AtData fullRecord(String value) => AtData()
  ..data = value
  ..metaData = (AtMetaData()
    ..ttl = 600000
    ..ttb = 1
    ..ttr = 10
    ..isCascade = true
    ..isBinary = true
    ..isEncrypted = true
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
    ..appMetadata = AppMetadata(providerId: 'p', additional: {'note': 'old'}));

/// [metaData] as it is compared between two writes made moments apart: a time
/// within an hour of this one was worked out from the clock.
Map<Object?, Object?> comparable(AtMetaData metaData) => {
      for (final MapEntry(key: field, value: held) in metaData.toJson().entries)
        field: switch (held is String ? DateTime.tryParse(held) : null) {
          final DateTime at
              when at.difference(DateTime.timestamp()).abs() <
                  const Duration(hours: 1) =>
            'from the clock',
          _ => held,
        }
    };

void main() {
  final refused = throwsA(isA<RecordNotAsExpected>());

  group('Given a record with an expiresAt', () {
    final DateTime expiresAt = DateTime.utc(2030, 1, 1, 12, 0, 0, 123, 456);
    final AtData stored = AtData()
      ..metaData = (AtMetaData()
        ..version = 3
        ..expiresAt = expiresAt);

    test('when it is judged at that instant, then it counts as no record', () {
      expect(liveRecordStored(stored, now: expiresAt), isFalse);
      expect(expectationHolds(stored, version: null, now: expiresAt), isTrue);
      expect(expectationHolds(stored, version: 3, now: expiresAt), isFalse);
    });

    test('when it is judged a microsecond before, then it is live', () {
      final DateTime before =
          expiresAt.subtract(const Duration(microseconds: 1));

      expect(liveRecordStored(stored, now: before), isTrue);
      expect(expectationHolds(stored, version: null, now: before), isFalse);
      expect(expectationHolds(stored, version: 3, now: before), isTrue);
    });
  });

  for (final backend in ['Hive', 'SQLite', 'Dual']) {
    group(backend, () {
      late StoreUnderTest underTest;
      late Store ks;

      setUp(() async {
        underTest = await StoreUnderTest.open(backend, 'conditional_put_');
        ks = underTest.ks;
      });

      tearDown(() => underTest.close());

      Future<int?> write(String value,
              {required int? version,
              bool skipCommit = false,
              String under = key}) =>
          (ks as ConditionalPut).putExpecting(under, record(value),
              version: version, skipCommit: skipCommit);

      int? commitIdIn(Store store) =>
          store.commitLog!.getLatestCommitEntry(key)?.commitId;

      /// Each store holds [value] at [version], its latest commit entry being
      /// [commitId].
      Future<void> expectHolds(String value,
          {required int version, required int? commitId}) async {
        for (final MapEntry(key: name, value: store)
            in underTest.stores.entries) {
          final stored = (await store.get(key))!;
          expect(stored.data, value, reason: '$name value');
          expect(stored.metaData!.version, version, reason: '$name version');
          expect(commitIdIn(store), commitId, reason: '$name commit entry');
        }
      }

      Future<void> expectHoldsNoRecord() async {
        for (final MapEntry(key: name, value: store)
            in underTest.stores.entries) {
          expect(await store.exists(key), isFalse,
              reason: '$name holds no record');
        }
      }

      /// The changes each store announces from now on.
      Map<String, List<String>> recordChanges() {
        final announced = <String, List<String>>{};
        for (final MapEntry(key: name, value: store)
            in underTest.stores.entries) {
          final changes = announced[name] = [];
          final subscription =
              store.changes.listen((change) => changes.add('$change'));
          addTearDown(subscription.cancel);
        }
        return announced;
      }

      group('Given no record under a key', () {
        test('when a write expects none, then it is stored at version 0',
            () async {
          final commitId = await write('new', version: null);

          expect(commitId, isNotNull);
          await expectHolds('new', version: 0, commitId: commitId);
        });

        test(
            'when a write expects version 0, then it is refused and nothing is stored',
            () async {
          await expectLater(write('new', version: 0), refused);

          await expectHoldsNoRecord();
          for (final store in underTest.stores.values) {
            expect(commitIdIn(store), isNull);
          }
        });
      });

      group('Given a record at version 0', () {
        late int? created;

        setUp(() async {
          created = await ks.put(key, record('old'));
          expect(created, isNotNull);
        });

        test(
            'when a write expects none, then it is refused and the record is as it was',
            () async {
          await expectLater(write('new', version: null), refused);

          await expectHolds('old', version: 0, commitId: created);
        });

        test('when a write expects version 0, then it is stored at version 1',
            () async {
          final commitId = await write('new', version: 0);

          expect(commitId, greaterThan(created!));
          await expectHolds('new', version: 1, commitId: commitId);
        });

        test(
            'when a write expects version 1, then it is refused and the record is as it was',
            () async {
          await expectLater(write('new', version: 1), refused);

          await expectHolds('old', version: 0, commitId: created);
        });

        test(
            'when its metadata alone has been written, then a write expecting version 0 is refused',
            () async {
          final metaCommitId = await ks.putMeta(key, AtMetaData()..ttl = 60000);

          await expectLater(write('new', version: 0), refused);

          await expectHolds('old', version: 1, commitId: metaCommitId);
        });
      });

      group('Given a record whose expiry has passed and which is still stored',
          () {
        late int? created;

        setUp(() async {
          created = await ks.put(
              key,
              AtData()
                ..data = 'old'
                ..metaData = (AtMetaData()
                  ..ttl = 1000
                  ..immutable = true
                  ..encoding = 'base64'),
              assertedTimestamps: AtAssertedTimestamps(
                  createdAt: DateTime.utc(2020, 1, 1),
                  expiresAt: DateTime.utc(2020, 1, 2)));
          expect(await (await ks.getExpiredKeys()).toList(), [key]);
        });

        test(
            'when a write expects none, then it is stored at version 0 and inherits nothing from the expired record',
            () async {
          final commitId = await write('new', version: null);

          expect(commitId, isNotNull);
          await expectHolds('new', version: 0, commitId: commitId);
          for (final MapEntry(key: name, value: store)
              in underTest.stores.entries) {
            final metaData = (await store.get(key))!.metaData!;
            expect(metaData.createdAt!.isAfter(DateTime.utc(2021)), isTrue,
                reason: '$name createdAt');
            expect(metaData.expiresAt, isNull, reason: '$name expiresAt');
            expect(metaData.ttl, isNull, reason: '$name ttl');
            expect(metaData.immutable, isNot(true), reason: '$name immutable');
            expect(metaData.encoding, isNull, reason: '$name encoding');
            expect(await store.nextExpiresAt(), isNull,
                reason: '$name reports no expiry');
          }
        });

        test(
            'when a write expects its version, then it is refused and the expired record is left as it was',
            () async {
          await expectLater(write('new', version: 0), refused);

          await expectHolds('old', version: 0, commitId: created);
          for (final MapEntry(key: name, value: store)
              in underTest.stores.entries) {
            final metaData = (await store.get(key))!.metaData!;
            expect(metaData.createdAt!.toUtc(), DateTime.utc(2020, 1, 1),
                reason: '$name createdAt');
            expect(metaData.expiresAt!.toUtc(), DateTime.utc(2020, 1, 2),
                reason: '$name expiresAt');
            expect(metaData.immutable, isTrue, reason: '$name immutable');
            expect(await (await store.getExpiredKeys()).toList(), [key],
                reason: '$name lists the record as expired');
          }
        });

        test(
            'when a write expects none, then no remove hook runs and only the new record is announced',
            () async {
          final hooks = <String>[];
          ks.preRemoveHooks.add((k, {required bool skipCommit}) async {
            hooks.add('pre $k skipCommit:$skipCommit');
          });
          ks.postRemoveHooks.add((k, {required bool skipCommit}) async {
            hooks.add('post $k skipCommit:$skipCommit');
          });
          final changes = recordChanges();

          await write('new', version: null);
          await pumpEventQueue();

          expect(hooks, isEmpty);
          expect(changes[backend], ['KeyAdded(lock.wavi@alice)']);
        });
      });

      final AtMetaData versionless = AtMetaData()
        ..createdAt = DateTime.utc(2021)
        ..updatedAt = DateTime.utc(2021);

      // NOTE SQLite does not read a record with no metadata back.
      for (final (String shape, AtMetaData? metaData) in [
        ('no version', versionless),
        if (backend != 'SQLite') ('no metadata', null),
      ]) {
        group('Given a stored record with $shape', () {
          test(
              'when a write expects none or a version, then it is refused and the record is as it was',
              () async {
            await ks.restore(
                key,
                AtData()
                  ..data = 'old'
                  ..metaData = metaData);
            expect((await ks.get(key))!.metaData?.version, isNull,
                reason: 'precondition');

            for (final int? version in [null, 0, 1]) {
              await expectLater(write('new', version: version), refused,
                  reason: 'expecting $version');
            }

            final stored = (await ks.get(key))!;
            expect(stored.data, 'old');
            expect(stored.metaData?.version, isNull);
          });
        });
      }

      group(
          'Given an expired record, and a write expecting none which the store cannot make',
          () {
        test(
            'when it is made, then the expired record and its commit entry are left as they were',
            () async {
          final int? created = await ks.put(key, record('old'),
              assertedTimestamps:
                  AtAssertedTimestamps(expiresAt: DateTime.utc(2020, 1, 2)));
          final AtData unwritable = record('new');
          if (backend == 'SQLite') {
            unwritable.metaData!.appMetadata = AppMetadata(
                providerId: 'p', additional: {'unencodable': Object()});
          } else {
            underTest.interposeBox().nextPutError =
                const FileSystemException('refused');
          }

          await expectLater(
              (ks as ConditionalPut)
                  .putExpecting(key, unwritable, version: null),
              throwsA(backend == 'SQLite'
                  ? isA<Error>()
                  : isA<DataStoreException>()));

          await expectHolds('old', version: 0, commitId: created);
          for (final MapEntry(key: name, value: store)
              in underTest.stores.entries) {
            expect(await (await store.getExpiredKeys()).toList(), [key],
                reason: '$name lists the record as expired');
          }
        });
      });

      if (backend == 'Hive') {
        group(
            'Given an expired record, and a write expecting none whose commit entry fails',
            () {
          test(
              'when it is made, then the new record is stored without a new commit entry, and only another write puts it right',
              () async {
            final int? created = await ks.put(key, record('old'),
                assertedTimestamps:
                    AtAssertedTimestamps(expiresAt: DateTime.utc(2020, 1, 2)));
            final box = underTest.interposeCommitLogBox()
              ..nextPutError = const FileSystemException('refused');

            await expectLater(write('new', version: null),
                throwsA(isA<DataStoreException>()));
            expect(box.nextPutError, isNull, reason: 'the box refused the put');
            await expectHolds('new', version: 0, commitId: created);

            await expectLater(write('new', version: null), refused);
            await expectHolds('new', version: 0, commitId: created);

            final int? rewritten = await ks.put(key, record('again'));
            expect(rewritten, greaterThan(created!));
            await expectHolds('again', version: 1, commitId: rewritten);
          });
        });
      }

      group('Given the same write made with and without an expectation', () {
        const String plainKey = 'plain.wavi@alice';
        const String expectingKey = 'expecting.wavi@alice';

        AtData written() => AtData()
          ..data = 'new'
          ..metaData = (AtMetaData()
            ..ttl = 600000
            ..ttb = 1
            ..ttr = 10
            ..encoding = 'hex');

        AtAssertedTimestamps asserted() => AtAssertedTimestamps(
            createdAt: DateTime.utc(2022),
            updatedAt: DateTime.utc(2022),
            expiresAt: DateTime.utc(2032),
            availableAt: DateTime.utc(2022));

        Future<void> start(String state, String under) async {
          if (state == 'no record') return;
          await ks.put(under, fullRecord('old'),
              assertedTimestamps: AtAssertedTimestamps(
                  createdAt: DateTime.utc(2021),
                  updatedAt: DateTime.utc(2021),
                  expiresAt: state == 'a live record'
                      ? DateTime.utc(2031)
                      : DateTime.utc(2021, 1, 2),
                  availableAt: DateTime.utc(2021)));
        }

        /// What [write] leaves under [under] in each store.
        Future<Map<String, Object?>> outcomeOf(
            String under, Future<int?> Function() write) async {
          final before = {
            for (final MapEntry(key: name, value: store)
                in underTest.stores.entries)
              name: store.commitLog!.lastCommittedSequenceNumber() ?? -1
          };
          final int? answer = await write();
          return {
            'answer': answer == -1 ? 'no commit id' : 'a commit id',
            for (final MapEntry(key: name, value: store)
                in underTest.stores.entries)
              name: {
                'value': (await store.get(under))!.data,
                'metadata': comparable((await store.get(under))!.metaData!),
                'commit operation': store.commitLog!
                    .getLatestCommitEntry(under)
                    ?.operation,
                'commit ids used':
                    (store.commitLog!.lastCommittedSequenceNumber() ?? -1) -
                        before[name]!,
              }
          };
        }

        for (final String state in [
          'no record',
          'a live record',
          'an expired record'
        ]) {
          for (final bool skipCommit in [false, true]) {
            test(
                'when it is made over $state with skipCommit $skipCommit, '
                'then both leave the same record and use the same commit ids',
                () async {
              await start(state, plainKey);
              await start(state, expectingKey);

              final plain = await outcomeOf(plainKey, () async {
                if (state == 'an expired record') {
                  await ks.remove(plainKey, skipCommit: true);
                }
                return ks.put(plainKey, written(),
                    skipCommit: skipCommit, assertedTimestamps: asserted());
              });
              final expecting = await outcomeOf(
                  expectingKey,
                  () => (ks as ConditionalPut).putExpecting(
                      expectingKey, written(),
                      version: state == 'a live record' ? 0 : null,
                      skipCommit: skipCommit,
                      assertedTimestamps: asserted()));

              expect(expecting, plain);
            });
          }
        }
      });

      group('Given a record that is not yet available', () {
        test('when a write expects none, then it is refused', () async {
          final created = await ks.put(key, record('old'),
              assertedTimestamps:
                  AtAssertedTimestamps(availableAt: DateTime.utc(2100)));
          expect((await ks.get(key))!.metaData!.availableAt!.toUtc(),
              DateTime.utc(2100));

          await expectLater(write('new', version: null), refused);

          await expectHolds('old', version: 0, commitId: created);
        });
      });

      group('Given a write that is refused', () {
        test(
            'when it is made, then no commit entry is made and no change is announced',
            () async {
          final created = await ks.put(key, record('old'));
          final changes = recordChanges();

          for (final skipCommit in [false, true]) {
            await expectLater(
                write('new', version: null, skipCommit: skipCommit), refused);
            await expectLater(
                write('new', version: 1, skipCommit: skipCommit), refused);
          }
          await pumpEventQueue();

          for (final MapEntry(key: name, value: store)
              in underTest.stores.entries) {
            expect(commitIdIn(store), created, reason: '$name commit entry');
            expect(store.commitLog!.lastCommittedSequenceNumber(), created,
                reason: '$name last commit id');
            expect(changes[name], isEmpty, reason: '$name changes');
          }
        });
      });

      group('Given a write that expects with skipCommit', () {
        test(
            'when its expectation holds, then it is stored and no commit entry is made',
            () async {
          final created = await ks.put(key, record('old'));

          expect(await write('new', version: 0, skipCommit: true), -1);

          await expectHolds('new', version: 1, commitId: null);
          for (final MapEntry(key: name, value: store)
              in underTest.stores.entries) {
            expect(store.commitLog!.lastCommittedSequenceNumber(), created,
                reason: '$name last commit id');
          }
        });
      });

      // NOTE each is over the limit of 248 and within the 255 a Hive box
      // takes: 250 characters, and 101 which Hive encodes to 253. SQLite
      // counts characters, so it does not find the second too long.
      final String tooLong = '${'a' * 239}.wavi@alice';
      final String tooLongEncoded = '${'😀' * 45}.wavi@alice';

      group('Given a key a put would refuse and no live record under it', () {
        // NOTE the dual-write store cannot hold a record under [tooLong]: its
        // SQLite copy refuses it.
        final overLong = <String, String>{
          if (backend != 'Dual') 'too long': tooLong,
          if (backend != 'SQLite') 'too long once encoded': tooLongEncoded,
        };
        final refusedKeys = {
          'invalid': 'lock.wavi',
          if (backend == 'Dual') 'too long': tooLong,
          ...overLong,
        };

        /// The type and message of what [operation] throws.
        Future<String> refusalOf(Future<Object?> operation) => operation.then(
            (answer) => fail('not refused, answered $answer'),
            onError: (Object e) => '${e.runtimeType}: $e');

        test(
            'when a write expects none, then it is refused as a put of that key is',
            () async {
          for (final MapEntry(key: what, value: refusedKey)
              in refusedKeys.entries) {
            final fromPut =
                await refusalOf(ks.put(refusedKey, record('new')));

            expect(
                await refusalOf(
                    write('new', version: null, under: refusedKey)),
                fromPut,
                reason: 'the key that is $what');
          }
        });

        test(
            'when a write expects a version, then it is refused and no record is stored',
            () async {
          for (final MapEntry(key: what, value: refusedKey)
              in refusedKeys.entries) {
            await expectLater(write('new', version: 0, under: refusedKey),
                throwsA(isA<Exception>()),
                reason: 'the key that is $what');
            for (final MapEntry(key: name, value: store)
                in underTest.stores.entries) {
              expect(await store.exists(refusedKey), isFalse,
                  reason: '$name, the key that is $what');
            }
          }
        });

        if (backend != 'SQLite') {
          test(
              'when it is too long only once encoded and a write expects a version, then it is refused as a put of that key is',
              () async {
            final fromPut =
                await refusalOf(ks.put(tooLongEncoded, record('new')));

            expect(
                await refusalOf(
                    write('new', version: 0, under: tooLongEncoded)),
                fromPut);
          });
        }

        test(
            'when a write expects none over an expired record, then it is refused and the expired record is left',
            () async {
          for (final MapEntry(key: what, value: refusedKey)
              in overLong.entries) {
            final fromPut =
                await refusalOf(ks.put(refusedKey, record('new')));
            await ks.putMeta(refusedKey, AtMetaData(),
                assertedTimestamps:
                    AtAssertedTimestamps(expiresAt: DateTime.utc(2020, 1, 2)));
            final created =
                ks.commitLog!.getLatestCommitEntry(refusedKey)?.commitId;
            expect(created, isNotNull, reason: 'the key that is $what');

            expect(
                await refusalOf(
                    write('new', version: null, under: refusedKey)),
                fromPut,
                reason: 'the key that is $what');

            for (final MapEntry(key: name, value: store)
                in underTest.stores.entries) {
              expect(await store.exists(refusedKey), isTrue,
                  reason: '$name keeps the expired record, $what');
              final stored = (await store.get(refusedKey))!;
              expect(stored.data, isNull, reason: '$name value, $what');
              expect(stored.metaData!.expiresAt!.toUtc(),
                  DateTime.utc(2020, 1, 2),
                  reason: '$name expiresAt, $what');
              expect(store.commitLog!.getLatestCommitEntry(refusedKey)?.commitId,
                  created,
                  reason: '$name commit entry, $what');
            }
          }
        });
      });

      group('Given a record stored under a key longer than a new key may be',
          () {
        // NOTE on Hive update:meta creates such a record.
        final longKey = backend == 'SQLite' ? tooLong : tooLongEncoded;

        test('when a write expects its version, then it is stored', () async {
          await expectLater(ks.put(longKey, record('new')),
              throwsA(isA<DataStoreException>()),
              reason: 'a put does not create a record under this key');
          await ks.putMeta(longKey, AtMetaData()..ttl = 60000);

          final commitId = await write('new', version: 0, under: longKey);

          expect(commitId, isNotNull);
          for (final MapEntry(key: name, value: store)
              in underTest.stores.entries) {
            final stored = (await store.get(longKey))!;
            expect(stored.data, 'new', reason: '$name value');
            expect(stored.metaData!.version, 1, reason: '$name version');
          }
        });
      });

      group('Given two writes started together', () {
        /// Starts a write of 'first' and then one of 'second', both expecting
        /// [version]. On Hive the first is held in its turn, its record not yet
        /// in the box, until the second has started.
        Future<(Object?, Object?)> writeTogether(int? version) async {
          final held = backend == 'SQLite'
              ? null
              : underTest.interposeBox().holdNextPut();
          final first = startInRoot(() => write('first', version: version));
          // NOTE SQLite's two writes start with no await between them.
          if (held != null) await held.reached;
          final second = startInRoot(() => write('second', version: version));
          await pumpEventQueue();
          held?.release();
          return (await first, await second);
        }

        test(
            'when both expect version 0, then one is stored and the other is refused',
            () async {
          await ks.put(key, record('old'));

          final (first, second) = await writeTogether(0);

          expect(first, isA<int>());
          expect(second, isA<RecordNotAsExpected>());
          await expectHolds('first', version: 1, commitId: first as int);
        });

        test(
            'when both expect none, then one is stored and the other is refused',
            () async {
          final (first, second) = await writeTogether(null);

          expect(first, isA<int>());
          expect(second, isA<RecordNotAsExpected>());
          await expectHolds('first', version: 0, commitId: first as int);
        });

        if (backend != 'SQLite') {
          test(
              'when the first stores an expired record and the second expects none, then the second is stored at version 0',
              () async {
            final held = underTest.interposeBox().holdNextPut();

            final first = startInRoot(() => underTest.hiveStore.put(
                key, record('first'),
                assertedTimestamps:
                    AtAssertedTimestamps(expiresAt: DateTime.utc(2020, 1, 2))));
            await held.reached;
            final second = startInRoot(() => write('second', version: null));
            await pumpEventQueue();
            held.release();

            expect(await first, isA<int>());
            final commitId = await second;
            expect(commitId, isA<int>());
            await expectHolds('second', version: 0, commitId: commitId as int);
          });
        }
      });

      group(
          'Given a write that expects a version and a removal of the same key',
          () {
        setUp(() async {
          await ks.put(key, record('old'));
        });

        test(
            'when the removal has its turn first, then the write is refused and no record is stored',
            () async {
          final held = backend == 'SQLite'
              ? null
              : underTest.interposeBox().holdNextDelete();

          final removal = startInRoot(() => ks.remove(key));
          if (held != null) await held.reached;
          final writing = startInRoot(() => write('new', version: 0));
          await pumpEventQueue();
          held?.release();
          final removeId = await removal;

          expect(removeId, isA<int>());
          expect(await writing, isA<RecordNotAsExpected>());
          await expectHoldsNoRecord();
          for (final MapEntry(key: name, value: store)
              in underTest.stores.entries) {
            expect(commitIdIn(store), removeId, reason: '$name commit entry');
            expect(store.commitLog!.getLatestCommitEntry(key)!.operation,
                CommitOp.DELETE,
                reason: '$name commit operation');
          }
        });

        test(
            'when the write has its turn first, then it is stored and the removal then removes it',
            () async {
          final changes = recordChanges();
          final box = backend == 'SQLite' ? null : underTest.interposeBox();
          final putHeld = box?.holdNextPut();
          final deleteHeld = box?.holdNextDelete();

          final writing = startInRoot(() => write('new', version: 0));
          if (putHeld != null) await putHeld.reached;
          final removal = startInRoot(() => ks.remove(key));
          await pumpEventQueue();
          putHeld?.release();
          final writeId = await writing;
          expect(writeId, isA<int>());
          if (deleteHeld != null) {
            await deleteHeld.reached;
            await expectHolds('new', version: 1, commitId: writeId as int);
            deleteHeld.release();
          }
          final removeId = await removal;
          await pumpEventQueue();

          expect(removeId, isA<int>());
          expect(removeId as int, greaterThan(writeId as int));
          expect(changes[backend],
              ['KeyUpdated(lock.wavi@alice)', 'KeyRemoved(lock.wavi@alice)']);
          await expectHoldsNoRecord();
          for (final MapEntry(key: name, value: store)
              in underTest.stores.entries) {
            expect(commitIdIn(store), removeId, reason: '$name commit entry');
          }
        });
      });

      if (backend != 'SQLite') {
        group(
            'Given a record that expires while a write expecting its version waits',
            () {
          test(
              'when the expired-keys pass removes it first, then the write is refused and no record is stored',
              () async {
            await ks.put(key, record('old'),
                assertedTimestamps:
                    AtAssertedTimestamps(expiresAt: DateTime.utc(2020, 1, 2)));
            final events = <String>[];
            final subscription = ks.changes.listen((change) {
              if (change is KeyRemoved) events.add('removed');
            });
            addTearDown(subscription.cancel);
            bool passReachedRecord = false;
            ks.preRemoveHooks.add((_, {required bool skipCommit}) async {
              passReachedRecord = true;
            });
            final held = underTest.interposeBox().holdNextPutOnceApplied();

            // A put holds the key's turn: the box has its live record, and the
            // store still lists the key as expired. The record's expiry is
            // moved into the past in the next turn, ahead of the pass.
            final put =
                startInRoot(() => underTest.hiveStore.put(key, record('live')));
            await held.reached;
            final live = (await ks.get(key))!;
            live.metaData!.expiresAt = DateTime.utc(2020, 1, 2);
            final expiry = startInRoot(() async {
              await underTest.hiveStore.restore(key, live);
              return null;
            });
            final pass = startInRoot(() => ks.deleteExpiredKeys());
            await pumpEventQueue();
            expect(passReachedRecord, isTrue,
                reason: 'the pass is queued for its turn');
            final writing =
                startInRoot(() => write('new', version: 1)).then((outcome) {
              events.add('refused');
              return outcome;
            });
            final issued = (await ks.get(key))!;
            expect(issued.data, 'live');
            expect(issued.metaData!.version, 1);
            expect(issued.metaData!.expiresAt, isNull,
                reason: 'the record is live when the write is issued');
            held.release();

            expect(await put, isA<int>());
            expect(await expiry, isNull);
            expect(await pass, isTrue);
            expect(await writing, isA<RecordNotAsExpected>());
            await pumpEventQueue();
            expect(events, ['removed', 'refused']);
            await expectHoldsNoRecord();
            for (final store in underTest.stores.values) {
              expect(commitIdIn(store), isNull);
            }
          });
        });
      }

      if (backend == 'Dual') {
        group('Given the dual-write store', () {
          test(
              'when a write is stored on the primary, then the secondary holds the same record',
              () async {
            await write('first', version: null);
            final commitId = await write('new', version: 0);

            await expectHolds('new', version: 1, commitId: commitId);
            final primary = (await ks.get(key))!.metaData!;
            final secondary =
                (await underTest.stores['Dual secondary']!.get(key))!.metaData!;
            expect(secondary.createdAt, primary.createdAt!.toUtc());
            expect(secondary.updatedAt, primary.updatedAt!.toUtc());
          });

          test(
              'when a write is refused on the primary, then the secondary is not written',
              () async {
            final created = await ks.put(key, record('old'));
            final secondary = underTest.stores['Dual secondary']!;
            await secondary.restore(
                key, (await secondary.get(key))!..data = 'secondary only');

            await expectLater(write('new', version: null), refused);
            await expectLater(write('new', version: 1), refused);

            expect((await secondary.get(key))!.data, 'secondary only');
            expect(commitIdIn(secondary), created);
          });
        });
      }
    });
  }
}
