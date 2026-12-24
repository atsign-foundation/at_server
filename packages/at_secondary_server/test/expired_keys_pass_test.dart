import 'dart:async';

import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'test_utils.dart';

const String key = 'lock.wavi@alice';

void main() {
  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group(backend.name, () {
      setUp(() async {
        await verbTestsSetUp(backend: backend);
        atDirectory = RefusingSecondaryAddressFinder();
        serve(alice);
      });

      tearDown(() async => await verbTestsTearDown());

      /// Sends an immutable update of [key] and returns the answer's first
      /// line.
      Future<String> update(String value, {int ttl = 60000}) async {
        final Connection client = aliceClient();
        await send('update:ttl:$ttl:immutable:true:$key $value', client);
        return client.writes.last.split('\n').first;
      }

      group(
          'Given an expired immutable record that the expired-keys pass has listed',
          () {
        late Completer<void> removal;
        late Future<void> pass;

        setUp(() async {
          expect(await update('old', ttl: 1), startsWith('data:'));
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(await keyValueStore.exists(key), isTrue,
              reason: 'an expired record is stored until it is removed');

          final Completer<void> listed = Completer<void>();
          removal = Completer<void>();
          keyValueStore.preRemoveHooks
              .add((k, {required bool skipCommit}) async {
            if (k == key && !listed.isCompleted) {
              listed.complete();
              await removal.future;
            }
          });
          pass = atServer.runHousekeepingSweep();
          await Future.any([listed.future, pass]);
          expect(listed.isCompleted, isTrue,
              reason: 'the pass has listed the record');
        });

        test(
            'when an update creates the record again before the pass removes it, then the pass leaves the new record in place and a second create is answered AT0032',
            () async {
          expect(await update('first'), startsWith('data:'),
              reason: 'stored while the pass has yet to remove the record');
          removal.complete();
          await pass;

          expect(await update('second'), startsWith('error:AT0032'));
          expect((await keyValueStore.get(key))?.data, 'first');
        });

        test(
            'when nothing writes the record before the pass removes it, then the pass removes it and a create succeeds',
            () async {
          removal.complete();
          await pass;

          expect(await keyValueStore.exists(key), isFalse);
          expect(await update('first'), startsWith('data:'));
          expect((await keyValueStore.get(key))?.data, 'first');
        });
      });
    });
  }
}
