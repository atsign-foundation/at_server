import 'dart:convert';

import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_persistence_secondary_server/hive.dart';
import 'package:at_persistence_secondary_server/sqlite.dart';
import 'package:at_secondary/src/notification/owed_record_states.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'failing_put_key_store.dart';
import 'test_utils.dart';

void main() {
  const String phone = '@bob:phone.wavi@alice';
  // NOTE the stored form: a later build reads what an earlier one wrote.
  const String phoneEntry =
      'private:84ec5d633c53f78e982bfe6bd39927f9.__owed@alice';

  setUpAll(() async => await verbTestsSetUpAll());

  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('${backend.name}:', () {
      late OwedRecordStates owed;

      setUp(() async {
        atDirectory = MockSecondaryAddressFinder();
        await verbTestsSetUp(backend: backend);
        serve(alice);
        owed = OwedRecordStates(keyValueStore, alice);
      });

      tearDown(() async => await verbTestsTearDown());

      /// Notes an update of [key], then stores it.
      Future<void> update(String key, String value,
          {DateTime? expiresAt, DateTime? availableAt}) async {
        await owed.noteUpdate(key);
        await keyValueStore.put(key, AtData()..data = value,
            assertedTimestamps: AtAssertedTimestamps(
                expiresAt: expiresAt, availableAt: availableAt));
      }

      /// Notes a delete of [key], then removes it.
      Future<void> delete(String key, {DateTime? deletedAt}) async {
        await owed.noteDelete(key, deletedAt: deletedAt);
        await keyValueStore.remove(key, deletedAt: deletedAt);
      }

      Future<OwedState> next(String key) async => (await owed.whatIsOwed(key))!;

      /// Acknowledges all that is owed of [key], returning what it was: the
      /// value of an update, null for a delete.
      Future<List<String?>> acknowledgeAll(String key) async {
        final List<String?> sent = [];
        final Set<String> ids = {};
        for (OwedState? state = await owed.whatIsOwed(key);
            state != null;
            state = await owed.whatIsOwed(key)) {
          expect(ids.add(state.id), isTrue, reason: 'each id is owed once');
          sent.add(_valueOf(state));
          await owed.acknowledged(key, state.id);
        }
        return sent;
      }

      /// Closes the store and opens it again from its files, as a start does.
      Future<void> restart() async {
        await notificationManager.close();
        await atServer.persistenceFactory.close();
        final bundle = await atServer.persistenceFactory.initialize(
            alice,
            switch (backend) {
              AtPersistenceBackendId.hive => HivePersistenceConfig(
                  storagePath: storageDir,
                  commitLogPath: storageDir,
                  accessLogPath: storageDir,
                  notificationStoragePath: storageDir),
              AtPersistenceBackendId.sqlite =>
                SqlitePersistenceConfig(storagePath: storageDir),
            });
        expect(bundle.keyValueStore, isNot(same(keyValueStore)));
        atServer.keyValueStore = keyValueStore = bundle.keyValueStore;
        await atServer.removeMalformedKeys();
        owed = OwedRecordStates(keyValueStore, alice);
      }

      group('Given an update of a record is owed', () {
        late String first;

        setUp(() async {
          await update(phone, 'v1');
          first = (await next(phone)).id;
        });

        test(
            'when it is updated again, then an acknowledgement of the first'
            ' clears nothing and one update with the latest value is owed',
            () async {
          await update(phone, 'v2');
          expect(await owed.acknowledged(phone, first), isTrue);

          final OwedState state = await next(phone);
          expect((state is OwedUpdate, _valueOf(state)), (true, 'v2'));
          expect(state.id, isNot(first));
          expect(await acknowledgeAll(phone), ['v2']);
          expect(await keyValueStore.exists(phoneEntry), isFalse);
        });

        test(
            'when it is deleted, then an acknowledgement of the update clears'
            ' nothing and one delete is owed', () async {
          await delete(phone);
          await owed.acknowledged(phone, first);

          expect(await next(phone), isA<OwedDelete>());
          expect(await acknowledgeAll(phone), [null]);
          expect(await keyValueStore.exists(phoneEntry), isFalse);
        });

        test(
            'when it is read again before an acknowledgement, then the id is'
            ' the same', () async {
          expect((await next(phone)).id, first);
        });

        test('when it is acknowledged, then nothing is owed', () async {
          expect(await owed.acknowledged(phone, first), isFalse);

          expect(await owed.whatIsOwed(phone), isNull);
          expect(await owed.listAll(), isEmpty);
          await owed.acknowledged(phone, first);
          expect(await owed.whatIsOwed(phone), isNull);
        });

        test(
            'when the removal of the record fails after it was noted, then an'
            ' update with the stored value is owed under a new id, and no'
            ' delete', () async {
          await owed.noteDelete(phone);

          expect((await next(phone)).id, isNot(first));
          expect(await acknowledgeAll(phone), ['v1']);
        });

        test(
            'when the removal of the record fails and the record then expires,'
            ' then a delete is owed under a third id, with no time from the'
            ' client', () async {
          await owed.noteDelete(phone, deletedAt: DateTime.utc(2026, 1, 2));
          final OwedState standing = await next(phone);
          expect(standing, isA<OwedUpdate>());
          await keyValueStore.remove(phone);

          final OwedState gone = await next(phone);
          expect((gone as OwedDelete).deletedAt, isNull);
          expect({first, standing.id, gone.id}, hasLength(3));
        });

        test('when the store is closed and opened again, then the id is kept',
            () async {
          await restart();

          final OwedState state = await next(phone);
          expect((state.id, _valueOf(state)), (first, 'v1'));
          expect(await owed.listAll(), [phone]);
        });

        test(
            'when the record is updated in another spelling, then one state is'
            ' owed, with the key as last typed', () async {
          await update('@bob:PHONE.wavi@alice', 'v2');

          expect(await owed.listAll(), ['@bob:PHONE.wavi@alice']);
          expect((await next(phone)).recordKey, '@bob:PHONE.wavi@alice');
          expect(await acknowledgeAll(phone), ['v2']);
        });

        test(
            'when a record of the same name for another atSign changes and is'
            ' acknowledged, then neither affects the other', () async {
          const String forCarol = '@carol:phone.wavi@alice';
          await update(forCarol, 'c1');
          expect(await owed.listAll(), unorderedEquals([phone, forCarol]));

          await owed.acknowledged(phone, (await next(forCarol)).id);
          expect((await next(phone)).id, first);
          expect(await acknowledgeAll(forCarol), ['c1']);
          expect((await next(phone)).id, first);
        });

        test(
            'when the next update cannot be noted, then the error reaches the'
            ' caller and what is owed stands', () async {
          final OwedRecordStates failing = OwedRecordStates(
              FailingPutKeyStore(keyValueStore)..failingPuts.add(phoneEntry),
              alice);

          await expectLater(
              failing.noteUpdate(phone), throwsA(isA<DataStoreException>()));
          await expectLater(
              failing.noteDelete(phone), throwsA(isA<DataStoreException>()));
          expect((await next(phone)).id, first);
        });
      });

      group('Given a record was deleted while owed and is created again', () {
        final DateTime deletedAt = DateTime.utc(2026, 1, 2, 3, 4, 5, 6);

        late String noted;

        setUp(() async {
          await update(phone, 'v1');
          await delete(phone, deletedAt: deletedAt);
          noted = (await next(phone)).id;
          await update(phone, 'v2');
        });

        test('then the delete, with the id it had, and then an update are owed',
            () async {
          final OwedState state = await next(phone);
          expect((state as OwedDelete).deletedAt, deletedAt);
          expect(state.id, noted);
          expect(await acknowledgeAll(phone), [null, 'v2']);
          expect(await keyValueStore.exists(phoneEntry), isFalse);
        });

        test('when it is updated again, then the delete keeps its id',
            () async {
          final String priorDelete = (await next(phone)).id;
          await update(phone, 'v3');

          expect((await next(phone)).id, priorDelete);
          expect(await acknowledgeAll(phone), [null, 'v3']);
        });

        test(
            'when the store is opened again and the delete is acknowledged,'
            ' then the update is owed', () async {
          final String priorDelete = (await next(phone)).id;
          await restart();

          expect((await next(phone)).id, priorDelete);
          expect(await acknowledgeAll(phone), [null, 'v2']);
        });

        test(
            'when it is deleted again, then one delete is owed, with the time'
            ' given for that', () async {
          final DateTime again = DateTime.utc(2026, 2);
          await delete(phone, deletedAt: again);

          expect((await next(phone) as OwedDelete).deletedAt, again);
          expect(await acknowledgeAll(phone), [null]);
        });

        test(
            'when the delete is acknowledged and the record then expires, then'
            ' the delete owed has no time from the client', () async {
          await owed.acknowledged(phone, (await next(phone)).id);
          await keyValueStore.remove(phone);

          expect((await next(phone) as OwedDelete).deletedAt, isNull);
        });
      });

      test(
          'Given a delete with the time the client gave, then it is owed with'
          ' that time', () async {
        final DateTime deletedAt = DateTime.utc(2026, 1, 2, 3, 4, 5, 6);
        await delete(phone, deletedAt: deletedAt);

        expect((await next(phone) as OwedDelete).deletedAt, deletedAt);
      });

      for (final bool removed in [false, true]) {
        group(
            'Given a record owed as an update has expired and '
            '${removed ? 'has been' : 'has not yet been'} removed', () {
          late String id;

          setUp(() async {
            await update(phone, 'v1');
            id = (await next(phone)).id;
            await keyValueStore.put(phone, AtData()..data = 'v1',
                assertedTimestamps:
                    AtAssertedTimestamps(expiresAt: DateTime.utc(2026)));
            if (removed) {
              await keyValueStore.deleteExpiredKeys();
            }
            expect(await keyValueStore.exists(phone), !removed);
          });

          test(
              'then a delete is owed under another id, which it keeps when the'
              ' store is opened again', () async {
            final OwedState state = await next(phone);
            expect(state, isA<OwedDelete>());
            expect(state.id, isNot(id));
            await owed.acknowledged(phone, id);
            expect((await next(phone)).id, state.id);

            await restart();
            expect((await next(phone)).id, state.id);
            expect(await acknowledgeAll(phone), [null]);
          });

          test(
              'when the new id cannot be stored, then the error reaches the'
              ' caller and the id stands', () async {
            await expectLater(
                OwedRecordStates(
                        FailingPutKeyStore(keyValueStore)
                          ..failingPuts.add(phoneEntry),
                        alice)
                    .whatIsOwed(phone),
                throwsA(isA<DataStoreException>()));
            expect(
                jsonDecode((await keyValueStore.get(phoneEntry))!.data!)['id'],
                id);
          });

          test('when it is created again, then a delete and an update are owed',
              () async {
            await owed.noteUpdate(phone);
            await keyValueStore.remove(phone);
            await keyValueStore.put(phone, AtData()..data = 'v2');

            expect((await next(phone)).id, isNot(id),
                reason: 'that is the id of an update');
            expect(await acknowledgeAll(phone), [null, 'v2']);
          });
        });
      }

      test(
          'Given a record that is not yet available, then an update with its'
          ' metadata is owed', () async {
        final DateTime availableAt = DateTime.utc(9000);
        await update(phone, 'v1', availableAt: availableAt);

        final OwedUpdate state = await next(phone) as OwedUpdate;
        expect(state.record.metaData?.availableAt, availableAt);
        expect(await acknowledgeAll(phone), ['v1']);
      });

      test('A record is owed from its note until its acknowledgement',
          () async {
        expect(await owed.isOwed(phone), isFalse);
        await update(phone, 'v1');
        expect(await owed.isOwed('@bob:PHONE.wavi@alice'), isTrue);
        await acknowledgeAll(phone);
        expect(await owed.isOwed(phone), isFalse);
      });

      test('Only a key in the namespace of what is owed is an entry', () {
        expect(OwedRecordStates.isEntry(phoneEntry), isTrue);
        expect(OwedRecordStates.isEntry(phoneEntry.toUpperCase()), isTrue);
        expect(OwedRecordStates.isEntry('@bob:x.__owed@alice'), isTrue);
        expect(OwedRecordStates.isEntry(phone), isFalse);
        expect(OwedRecordStates.isEntry('@bob:__owed.wavi@alice'), isFalse);
      });

      test('What is owed is stored as one private record of the atServer',
          () async {
        await update(phone, 'v1');
        final String id = (await next(phone)).id;
        final AtData? stored = await keyValueStore.get(phoneEntry);

        expect(jsonDecode(stored!.data!), {'key': phone, 'id': id});
        expect(id, matches(_uuidV4));

        await delete(phone, deletedAt: DateTime.utc(2026, 1, 2, 3, 4, 5, 6));
        expect(jsonDecode((await keyValueStore.get(phoneEntry))!.data!).keys,
            ['key', 'id', 'isDelete', 'deletedAt']);
        await update(phone, 'v2');
        final Map<String, dynamic> json =
            jsonDecode((await keyValueStore.get(phoneEntry))!.data!);
        expect(json.keys, ['key', 'id', 'priorDeleteId', 'deletedAt']);
        expect(json['priorDeleteId'], matches(_uuidV4));
        expect(json['deletedAt'], '2026-01-02T03:04:05.006Z');
      });

      test('What is owed has no commit entry and is in no scan or sync',
          () async {
        await keyValueStore.put(phone, AtData()..data = 'v1');
        final int? last = atCommitLog.lastCommittedSequenceNumber();
        await owed.noteUpdate(phone);
        await owed.noteDelete(phone);
        expect(atCommitLog.lastCommittedSequenceNumber(), last);
        expect(await keyValueStore.exists(phoneEntry), isTrue);
        for (final String command in [
          'scan:showhidden:true',
          'scan:showhidden:true .*',
          'scan:cl:showhidden:true',
          'sync:from:-1:limit:1000',
        ]) {
          final Connection client = aliceClient();
          await send(command, client);

          expect(client.writes.join(), contains('phone.wavi'), reason: command);
          expect(client.writes.join(), isNot(contains('__owed')),
              reason: command);
        }

        await owed.acknowledged(phone, (await next(phone)).id);
        expect(await keyValueStore.exists(phoneEntry), isFalse);
        expect(atCommitLog.lastCommittedSequenceNumber(), last);
        expect([
          await for (final CommitEntry entry in atCommitLog.iterate())
            entry.atKey
        ], [
          phone
        ]);
      });
    });
  }
}

final RegExp _uuidV4 =
    RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-'
        r'[0-9a-f]{12}$');

String? _valueOf(OwedState state) => switch (state) {
      OwedUpdate(:final record) => record.data,
      OwedDelete() => null,
    };
