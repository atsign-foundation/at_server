import 'dart:async';
import 'dart:io';

import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_persistence_secondary_server/dual.dart';
import 'package:at_persistence_secondary_server/hive.dart';
import 'package:at_persistence_secondary_server/sqlite.dart';
import 'package:hive/hive.dart';
import 'package:test/fake.dart';
import 'package:test/test.dart';

typedef Store = AtKeyValueStore<String, AtData, AtMetaData?>;

const String key = 'lock.wavi@alice';

/// The most deleted entries Hive's default strategy leaves uncompacted.
const int deletedEntriesBeforeCompaction = 60;

AtData record(String value, {int? ttl}) => AtData()
  ..data = value
  ..metaData = (AtMetaData()..ttl = ttl);

void main() {
  for (final backend in ['Hive', 'SQLite', 'Dual']) {
    group(backend, () {
      late Directory tempDir;
      late AtPersistenceFactory factory;
      late AtPersistenceBundle bundle;
      late Store ks;

      setUp(() async {
        tempDir = await Directory.systemTemp.createTemp('expired_keys_pass_');
        final hiveConfig = HivePersistenceConfig.serverDefaults(
          storagePath: '${tempDir.path}/hive',
          commitLogPath: '${tempDir.path}/commitLog',
          accessLogPath: '${tempDir.path}/accessLog',
          notificationStoragePath: '${tempDir.path}/notification',
        );
        final sqliteConfig = SqlitePersistenceConfig.serverDefaults(
            storagePath: '${tempDir.path}/sqlite');
        final AtPersistenceConfig config;
        switch (backend) {
          case 'Hive':
            factory = HiveAtPersistenceFactory();
            config = hiveConfig;
          case 'SQLite':
            factory = SqliteAtPersistenceFactory();
            config = sqliteConfig;
          default:
            factory = DualWriteAtPersistenceFactory(
                HiveAtPersistenceFactory(), SqliteAtPersistenceFactory());
            config = DualWritePersistenceConfig(
                primary: hiveConfig, secondary: sqliteConfig);
        }
        bundle = await factory.initialize('@alice', config);
        ks = bundle.keyValueStore;
      });

      tearDown(() async {
        await factory.close();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      Map<String, Store> storesUnderTest() {
        final b = bundle;
        return {
          backend: ks,
          if (b is DualWriteBundle) 'Dual secondary': b.secondary.keyValueStore,
        };
      }

      HiveAtKeyValueStore hiveStore() {
        final b = bundle;
        return (b is DualWriteBundle ? b.primary.keyValueStore : ks)
            as HiveAtKeyValueStore;
      }

      _InterposedBox interposeBox() {
        final store = hiveStore();
        final box = _InterposedBox(store.getBox() as LazyBox);
        store.hive = _InterposedHive(box);
        return box;
      }

      /// The box's changes from now on, in the order it applied them.
      List<String> recordBoxChanges() {
        final changes = <String>[];
        final subscription = hiveStore()
            .getBox()
            .watch()
            .listen((e) => changes.add(e.deleted ? 'delete' : 'put'));
        addTearDown(subscription.cancel);
        return changes;
      }

      Future<void> storeExpiredRecord() async {
        await ks.put(key, record('old', ttl: 1));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      /// Leaves the box one deleted entry short of compacting.
      Future<void> bringBoxToCompactionThreshold() async {
        for (int i = 0; i < deletedEntriesBeforeCompaction; i++) {
          await ks.put('filler$i.wavi@alice', record('x'), skipCommit: true);
          await ks.remove('filler$i.wavi@alice', skipCommit: true);
        }
      }

      Future<void> expectHoldsNewRecord(int? commitId) async {
        expect(commitId, isNotNull);
        for (final MapEntry(key: name, value: store)
            in storesUnderTest().entries) {
          expect(await store.exists(key), isTrue,
              reason: '$name holds the new record');
          final stored = (await store.get(key))!;
          expect(stored.data, 'new', reason: '$name holds the new value');
          expect(stored.metaData!.expiresAt, isNotNull);
          expect(await store.nextExpiresAt(), stored.metaData!.expiresAt,
              reason: '$name reports the new record\'s expiry');
          expect(await (await store.getExpiredKeys()).toList(), isEmpty,
              reason: '$name lists the new record as unexpired');
          expect(store.commitLog!.getLatestCommitEntry(key)?.commitId, commitId,
              reason: '$name holds the new record\'s commit entry');
        }
      }

      Future<void> expectHoldsNoRecord() async {
        for (final MapEntry(key: name, value: store)
            in storesUnderTest().entries) {
          expect(await store.exists(key), isFalse,
              reason: '$name holds no record');
          expect(await store.nextExpiresAt(), isNull,
              reason: '$name reports no expiry');
        }
      }

      void expectHoldsCommitEntryOfRemove(int? commitId) {
        for (final MapEntry(key: name, value: store)
            in storesUnderTest().entries) {
          final entry = store.commitLog!.getLatestCommitEntry(key);
          expect(entry?.commitId, commitId,
              reason: '$name holds the remove\'s commit entry');
          expect(entry?.operation, CommitOp.DELETE);
        }
      }

      /// The keys whose post-remove hooks run from now on.
      List<String> recordPostRemoves() {
        final removed = <String>[];
        ks.postRemoveHooks.add((removedKey, {required bool skipCommit}) async {
          removed.add(removedKey);
        });
        return removed;
      }

      /// The removals of [key] that each store announces from now on.
      Map<String, List<KeyRemoved>> recordAnnouncedRemovals() {
        final announced = <String, List<KeyRemoved>>{};
        for (final MapEntry(key: name, value: store)
            in storesUnderTest().entries) {
          final removals = announced[name] = [];
          final subscription = store.changes.listen((change) {
            if (change is KeyRemoved && change.key == key) removals.add(change);
          });
          addTearDown(subscription.cancel);
        }
        return announced;
      }

      group(
          'Given an expired record that deleteExpiredKeys has listed and not yet removed',
          () {
        late bool passReachedRecord;

        void beforePassRemovesRecord(Future<void> Function() action) {
          ks.preRemoveHooks.add((_, {required bool skipCommit}) async {
            if (passReachedRecord) return;
            passReachedRecord = true;
            await action();
          });
        }

        setUp(() async {
          passReachedRecord = false;
          await storeExpiredRecord();
        });

        test(
            'when a put replaces the record, then the pass keeps the new record, its expiry and its commit entry',
            () async {
          int? commitId;
          beforePassRemovesRecord(() async {
            commitId = await ks.put(key, record('new', ttl: 60000));
          });

          await ks.deleteExpiredKeys();

          expect(passReachedRecord, isTrue);
          await expectHoldsNewRecord(commitId);
        });

        test(
            'when a create of the record has started and not finished, then the pass keeps the new record, its expiry and its commit entry',
            () async {
          Future<int?>? create;
          beforePassRemovesRecord(() async {
            create = ks.create(key, record('new', ttl: 60000));
          });

          await ks.deleteExpiredKeys();

          expect(passReachedRecord, isTrue);
          await expectHoldsNewRecord(await create);
        });

        test(
            "when a remove of the record is committed, then the pass keeps that remove's commit entry",
            () async {
          int? commitId;
          beforePassRemovesRecord(() async {
            commitId = await ks.remove(key);
          });

          await ks.deleteExpiredKeys();

          expect(passReachedRecord, isTrue);
          expect(commitId, isNotNull);
          await expectHoldsNoRecord();
          expectHoldsCommitEntryOfRemove(commitId);
        });

        test(
            'when nothing writes the record, then the pass removes it and its commit entry',
            () async {
          beforePassRemovesRecord(() async {
            for (final store in storesUnderTest().values) {
              expect(await store.exists(key), isTrue);
              expect(store.commitLog!.getLatestCommitEntry(key), isNotNull);
            }
          });

          await ks.deleteExpiredKeys();

          expect(passReachedRecord, isTrue);
          await expectHoldsNoRecord();
          for (final MapEntry(key: name, value: store)
              in storesUnderTest().entries) {
            expect(store.commitLog!.getLatestCommitEntry(key), isNull,
                reason: '$name holds no commit entry');
          }
        });

        test(
            'when a put replaces the record, then its post-remove hooks do not run',
            () async {
          final postRemoves = recordPostRemoves();
          int? commitId;
          beforePassRemovesRecord(() async {
            commitId = await ks.put(key, record('new', ttl: 60000));
          });

          await ks.deleteExpiredKeys();

          expect(passReachedRecord, isTrue);
          expect(commitId, isNotNull);
          expect(postRemoves, isEmpty);
        });

        test(
            'when nothing writes the record, then its post-remove hooks run once',
            () async {
          final postRemoves = recordPostRemoves();

          await ks.deleteExpiredKeys();

          expect(postRemoves, [key]);
        });

        test(
            'when a put replaces the record, then no removal of it is announced',
            () async {
          final announced = recordAnnouncedRemovals();
          int? commitId;
          beforePassRemovesRecord(() async {
            commitId = await ks.put(key, record('new', ttl: 60000));
          });

          await ks.deleteExpiredKeys();
          await pumpEventQueue();

          expect(passReachedRecord, isTrue);
          expect(commitId, isNotNull);
          for (final MapEntry(key: name, value: removals)
              in announced.entries) {
            expect(removals, isEmpty, reason: '$name keeps the new record');
          }
        });

        test(
            'when nothing writes the record, then its removal is announced once',
            () async {
          final announced = recordAnnouncedRemovals();

          await ks.deleteExpiredKeys();
          await pumpEventQueue();

          for (final MapEntry(key: name, value: removals)
              in announced.entries) {
            expect(removals, hasLength(1), reason: '$name removes the record');
          }
        });
      });

      group(
          'Given two expired records and a pre-remove hook that deals with the first itself',
          () {
        const String otherKey = 'other.wavi@alice';

        /// The first key the hook is called for, which it deals with itself.
        String? first;

        setUp(() async {
          first = null;
          await ks.put(otherKey, record('old', ttl: 1));
          await storeExpiredRecord();
          ks.preRemoveHooks.add((k, {required bool skipCommit}) async {
            first ??= k;
            if (k == first) throw const KeyRemovalSettled();
          });
        });

        test(
            'when deleteExpiredKeys runs, then it leaves the first record as the hook left it and removes the second',
            () async {
          final commitIds = {
            for (final k in [key, otherKey])
              k: ks.commitLog!.getLatestCommitEntry(k)?.commitId
          };
          expect(commitIds.values, everyElement(isNotNull));
          final postRemoves = recordPostRemoves();

          expect(await ks.deleteExpiredKeys(), isTrue);

          expect(first, isIn([key, otherKey]));
          final second = first == key ? otherKey : key;
          for (final MapEntry(key: name, value: store)
              in storesUnderTest().entries) {
            expect(await store.exists(first!), isTrue,
                reason: '$name holds the first record');
            expect((await store.get(first!))!.data, 'old');
            expect(store.commitLog!.getLatestCommitEntry(first!)?.commitId,
                commitIds[first],
                reason: '$name holds the first record\'s commit entry');
            expect(await store.exists(second), isFalse,
                reason: '$name holds no second record');
            expect(store.commitLog!.getLatestCommitEntry(second), isNull,
                reason: '$name holds no commit entry of the second record');
          }
          expect(postRemoves, [second]);
        });

        test(
            'when remove is called for the first record, then the remove throws KeyRemovalSettled and the record stays',
            () async {
          final commitId = ks.commitLog!.getLatestCommitEntry(key)?.commitId;
          expect(commitId, isNotNull);
          final postRemoves = recordPostRemoves();

          await expectLater(ks.remove(key), throwsA(isA<KeyRemovalSettled>()));

          for (final MapEntry(key: name, value: store)
              in storesUnderTest().entries) {
            expect(await store.exists(key), isTrue,
                reason: '$name holds the record');
            expect(
                store.commitLog!.getLatestCommitEntry(key)?.commitId, commitId,
                reason: '$name holds the record\'s commit entry');
          }
          expect(postRemoves, isEmpty);
        });
      });

      group('Given a key that the store does not hold', () {
        test(
            'when remove is called for it, then the remove is committed as a delete and its post-remove hooks run',
            () async {
          await expectHoldsNoRecord();
          final postRemoves = recordPostRemoves();

          final commitId = await ks.remove(key);

          expect(commitId, isNotNull);
          expectHoldsCommitEntryOfRemove(commitId);
          expect(postRemoves, [key]);
        });
      });

      group('Given a create of a new key that has started and not finished',
          () {
        test(
            'when a remove of the same key starts behind it, then the record is removed',
            () async {
          final create = ks.create(key, record('new', ttl: 60000));
          final remove = ks.remove(key);
          if (backend != 'SQLite') {
            expect(hiveStore().getBox().isEmpty, isTrue,
                reason: 'the remove starts before the box holds the record');
          }

          final (createId, removeId) = await (create, remove).wait;

          expect(createId, isNotNull);
          expect(removeId, isNotNull);
          await expectHoldsNoRecord();
          expectHoldsCommitEntryOfRemove(removeId);
          expect(removeId, greaterThan(createId!),
              reason: 'the remove is committed behind the create');
        });

        if (backend != 'SQLite') {
          test(
              'when a remove of the same key starts behind a create written in capitals, then the record is removed',
              () async {
            final create =
                ks.create(key.toUpperCase(), record('new', ttl: 60000));
            final remove = ks.remove(key);

            final (_, removeId) = await (create, remove).wait;

            await expectHoldsNoRecord();
            expectHoldsCommitEntryOfRemove(removeId);
          });
        }
      });

      if (backend != 'SQLite') {
        group(
            'Given an expired record whose removal by deleteExpiredKeys makes Hive compact its box',
            () {
          setUp(() async {
            await bringBoxToCompactionThreshold();
            await storeExpiredRecord();
          });

          test(
              'when a create of the record starts behind that removal, then the new record keeps its expiry and its commit entry',
              () async {
            final boxFile = File(hiveStore().getBox().path!);
            final boxChanges = recordBoxChanges();
            Future<int?>? create;
            // NOTE a microtask runs before the queued delete's file write can
            // complete.
            interposeBox().onDeleteQueued = () => scheduleMicrotask(() {
                  create = ks.create(key, record('new', ttl: 60000));
                });
            final lengthBeforePass = boxFile.lengthSync();

            await ks.deleteExpiredKeys();
            final commitId = await create;

            expect(boxChanges, ['delete', 'put'],
                reason: 'the create is behind the removal');
            expect(boxFile.lengthSync(), lessThan(lengthBeforePass),
                reason: 'the removal compacts the box');
            await expectHoldsNewRecord(commitId);
          });
        });

        group('Given a write of a record that makes Hive compact its box', () {
          late AtData recordToRestore;

          setUp(() async {
            await bringBoxToCompactionThreshold();
            await ks.put(key, record('old'));
            // NOTE whole milliseconds, which is what a stored record keeps.
            final now = DateTime.fromMillisecondsSinceEpoch(
                DateTime.timestamp().millisecondsSinceEpoch,
                isUtc: true);
            recordToRestore = (await ks.get(key))!
              ..data = 'first'
              ..metaData!.expiresAt = now.add(const Duration(milliseconds: 1));
          });

          final firstWrites = <String, Future<void> Function()>{
            'create': () => ks.create(key, record('first', ttl: 1)),
            'put': () => ks.put(key, record('first', ttl: 1)),
            'putAll': () =>
                ks.putAll(key, record('first'), AtMetaData()..ttl = 1),
            'putMeta': () => ks.putMeta(key, AtMetaData()..ttl = 1),
            'restore': () => ks.restore(key, recordToRestore),
          };

          for (final MapEntry(key: verb, value: firstWrite)
              in firstWrites.entries) {
            group('by $verb', () {
              test(
                  "when a second write of the record starts behind it, then the store reports the second write's expiry and the expired-keys pass keeps the record",
                  () async {
                final boxChanges = recordBoxChanges();
                final box = interposeBox();
                final lengthBeforeWrites = box.fileLength;

                final first = firstWrite();
                final secondWrite = ks.create(key, record('new', ttl: 60000));
                final (_, commitId) = await (first, secondWrite).wait;

                expect(boxChanges, ['put', 'put']);
                expect(box.fileLengthsAfterChanges.first,
                    lessThan(lengthBeforeWrites),
                    reason: 'the first write compacts the box');
                await expectHoldsNewRecord(commitId);

                await Future<void>.delayed(const Duration(milliseconds: 10));
                await ks.deleteExpiredKeys();

                await expectHoldsNewRecord(commitId);
              });
            });
          }
        });

        group(
            'Given a committed remove of a record that makes Hive compact its box',
            () {
          setUp(() async {
            await bringBoxToCompactionThreshold();
            await ks.put(key, record('old'));
          });

          test(
              "when a create of the record starts behind it, then the record's latest commit entry is the create's",
              () async {
            final boxChanges = recordBoxChanges();
            final box = interposeBox();
            final lengthBeforeRemove = box.fileLength;

            final remove = ks.remove(key);
            final create = ks.create(key, record('new', ttl: 60000));
            final (removeId, createId) = await (remove, create).wait;

            expect(boxChanges, ['delete', 'put'],
                reason: 'the create is behind the remove');
            expect(
                box.fileLengthsAfterChanges.first, lessThan(lengthBeforeRemove),
                reason: 'the remove compacts the box');
            expect(removeId, isNotNull);
            for (final MapEntry(key: name, value: store)
                in storesUnderTest().entries) {
              final entry = store.commitLog!.getLatestCommitEntry(key);
              expect(entry?.operation, isNot(CommitOp.DELETE),
                  reason: '$name holds the create\'s commit entry');
              expect(entry?.commitId, createId,
                  reason: '$name holds the create\'s commit entry');
            }
            await expectHoldsNewRecord(createId);
          });
        });

        group('Given a write of a key that the store refuses', () {
          test(
              'when a second write of the key follows, then the second write is answered',
              () async {
            final box = interposeBox()
              ..nextPutError =
                  const FileSystemException('No space left on device');

            final first = ks.create(key, record('first', ttl: 60000));
            final secondWrite = ks.create(key, record('new', ttl: 60000));

            await expectLater(first, throwsA(isA<DataStoreException>()));
            final commitId = await secondWrite.timeout(
                const Duration(seconds: 5),
                onTimeout: () => fail('the second write is not answered'));

            expect(box.nextPutError, isNull, reason: 'the box refused the put');
            await expectHoldsNewRecord(commitId);
          });
        });

        group(
            'Given a remove of a record and a create of it queued behind that remove',
            () {
          test(
              'when a second remove is called once the first remove has finished, then the record is removed',
              () async {
            await ks.put(key, record('old'));

            final firstRemove = ks.remove(key);
            final create = ks.create(key, record('new', ttl: 60000));
            await firstRemove;
            expect(hiveStore().getBox().isEmpty, isTrue,
                reason: 'the second remove starts before the box holds '
                    'the new record');
            final secondRemove = ks.remove(key);
            final (_, removeId) = await (create, secondRemove).wait;

            await expectHoldsNoRecord();
            expectHoldsCommitEntryOfRemove(removeId);
          });
        });
      }

      if (backend == 'Hive') {
        group('Given a stored record with an expiry', () {
          test(
              "when a put with a later expiry fails in the box, then the store still reports the stored record's expiry",
              () async {
            await ks.put(key, record('old', ttl: 60000));
            final expiresAt = (await ks.get(key))!.metaData!.expiresAt;
            expect(expiresAt, isNotNull);
            final box = interposeBox()
              ..nextPutError =
                  const FileSystemException('No space left on device');

            await expectLater(ks.put(key, record('new', ttl: 120000)),
                throwsA(isA<DataStoreException>()));

            expect(box.nextPutError, isNull, reason: 'the box refused the put');
            final stored = (await ks.get(key))!;
            expect(stored.data, 'old');
            expect(stored.metaData!.expiresAt, expiresAt);
            expect(await ks.nextExpiresAt(), expiresAt);
          });
        });

        group(
            'Given a write whose box write throws and whose record cannot be read back',
            () {
          for (final Object readBackError in [
            const FileSystemException('Input/output error'),
            HiveError('unreadable frame'),
          ]) {
            test(
                'when put is called and the read back throws ${readBackError.runtimeType}, then it throws DataStoreException for the write',
                () async {
              final box = interposeBox()
                ..nextPutError =
                    const FileSystemException('No space left on device')
                ..nextGetError = readBackError;

              await expectLater(
                  ks.put(key, record('new', ttl: 60000)),
                  throwsA(isA<DataStoreException>().having((e) => e.message,
                      'message', contains('No space left on device'))));

              expect(box.nextPutError, isNull,
                  reason: 'the box refused the put');
              expect(box.nextGetError, isNull,
                  reason: 'the box refused the read back');
            });
          }
        });

        group(
            'Given writes and removals of several keys, one of which the store refuses',
            () {
          test(
              'when all of them have finished, then the store holds no key as in progress',
              () async {
            final operations = [
              ks.create('first.wavi@alice', record('x')),
              ks.put('second.wavi@alice', record('x')),
              ks.remove('first.wavi@alice'),
              ks.put('second.wavi@alice', record('y')),
            ];
            final refused = expectLater(
                ks.create('${'k' * 250}.wavi@alice', record('x')),
                throwsA(isA<DataStoreException>()));
            expect(hiveStore().keysWithOperationsInProgress, greaterThan(0));

            await Future.wait([...operations, refused]);

            expect(hiveStore().keysWithOperationsInProgress, 0);
          });
        });

        group(
            'Given a removeMany of a record that has started and not finished',
            () {
          test(
              'when a create of the same key starts behind it, then the new record keeps its expiry and its commit entry',
              () async {
            await bringBoxToCompactionThreshold();
            await ks.put(key, record('old', ttl: 600000));
            final boxFile = File(hiveStore().getBox().path!);
            final lengthBeforeRemoval = boxFile.lengthSync();
            final boxChanges = recordBoxChanges();

            final removal = ks.removeMany([key], skipCommit: true);
            final create = ks.create(key, record('new', ttl: 60000));

            expect(await removal, 1);
            final commitId = await create;
            expect(boxChanges, ['delete', 'put'],
                reason: 'the create is behind the removal');
            expect(boxFile.lengthSync(), lessThan(lengthBeforeRemoval),
                reason: 'the removal compacts the box');
            await expectHoldsNewRecord(commitId);
          });
        });

        group('Given a committed remove of a record that has started', () {
          test(
              'when a removeMany of the same key that commits nothing starts behind it, then it removes nothing and the remove keeps its commit entry',
              () async {
            await ks.put(key, record('old', ttl: 600000));
            final announced = recordAnnouncedRemovals();
            final postRemoves = recordPostRemoves();

            final remove = ks.remove(key);
            final removeMany = ks.removeMany([key], skipCommit: true);

            final removeId = await remove;
            expect(await removeMany, 0);
            await pumpEventQueue();
            await expectHoldsNoRecord();
            expectHoldsCommitEntryOfRemove(removeId);
            expect(announced[backend], hasLength(1),
                reason: 'only the remove announces a removal');
            expect(postRemoves, [key],
                reason: 'only the remove runs the post-remove hooks');
          });
        });

        group(
            'Given a put whose record is stored and whose compaction then fails',
            () {
          late Directory compactionFileBlocker;

          setUp(() async {
            await bringBoxToCompactionThreshold();
            await storeExpiredRecord();
            // NOTE Hive cannot open its compaction file where a directory is.
            compactionFileBlocker = Directory('${hiveStore().getBox().path!}c')
              ..createSync();
          });

          test(
              "when the put throws, then the store reports the stored record's expiry and the expired-keys pass keeps the record",
              () async {
            final boxFile = File(hiveStore().getBox().path!);
            final boxChanges = recordBoxChanges();
            final lengthBeforePut = boxFile.lengthSync();

            await expectLater(
                ks.put(key, record('new', ttl: 60000)),
                throwsA(isA<DataStoreException>().having((e) => e.message,
                    'message', contains(compactionFileBlocker.path))));

            expect(boxChanges, ['put'], reason: 'the box took the put');
            expect(boxFile.lengthSync(), greaterThan(lengthBeforePut),
                reason: 'the box is not compacted');
            final stored = (await ks.get(key))!;
            expect(stored.data, 'new');
            expect(stored.metaData!.expiresAt, isNotNull);
            expect(await ks.nextExpiresAt(), stored.metaData!.expiresAt,
                reason: 'the store reports the stored record\'s expiry');

            await ks.deleteExpiredKeys();

            expect(await ks.exists(key), isTrue,
                reason: 'the pass keeps the stored record');
            expect((await ks.get(key))!.data, 'new');
          });
        });
      }
    });
  }
}

/// Forwards to a store's own box, reporting a queued delete, failing a put or a
/// get on request and recording the box file's length after each change.
class _InterposedBox extends Fake implements LazyBox<dynamic> {
  final LazyBox<dynamic> _box;
  void Function()? onDeleteQueued;
  Object? nextPutError;
  Object? nextGetError;

  /// The box file's length as each put or delete finished, in call order.
  final List<int?> fileLengthsAfterChanges = [];

  _InterposedBox(this._box);

  int get fileLength => File(_box.path!).lengthSync();

  Future<void> _recordFileLengthAfter(Future<void> change) {
    final index = fileLengthsAfterChanges.length;
    fileLengthsAfterChanges.add(null);
    change.then((_) => fileLengthsAfterChanges[index] = fileLength).ignore();
    return change;
  }

  @override
  bool get isOpen => _box.isOpen;

  @override
  bool containsKey(dynamic key) => _box.containsKey(key);

  @override
  Future<dynamic> get(dynamic key, {dynamic defaultValue}) async {
    final error = nextGetError;
    if (error != null) {
      nextGetError = null;
      throw error;
    }
    return _box.get(key, defaultValue: defaultValue);
  }

  @override
  Future<void> put(dynamic key, dynamic value) async {
    final error = nextPutError;
    if (error != null) {
      nextPutError = null;
      throw error;
    }
    await _recordFileLengthAfter(_box.put(key, value));
  }

  @override
  Future<void> delete(dynamic key) {
    final deleted = _recordFileLengthAfter(_box.delete(key));
    onDeleteQueued?.call();
    return deleted;
  }

  @override
  Future<void> close() => _box.close();
}

class _InterposedHive extends Fake implements HiveInterface {
  final _InterposedBox _box;

  _InterposedHive(this._box);

  @override
  LazyBox<E> lazyBox<E>(String name) => _box as LazyBox<E>;
}
