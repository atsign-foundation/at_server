import 'dart:async';
import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'test_utils.dart';

/// Catalogue: features/keys/value_size_bound.feature
void main() {
  const String shared = '@bob:big.wavi@alice';
  const String unshared = 'big.wavi@alice';
  const int bound = 10230000;

  setUpAll(() async => await verbTestsSetUpAll());

  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('${backend.name}:', () {
      late Connection client;

      setUp(() async {
        await setUpAtSignBound(backend: backend);
        // NOTE delivery to @bob waits, so what is queued for it stays queued.
        when(() => mockSecondaryAddressFinder.findSecondary(bob))
            .thenAnswer((_) => Completer<at_lookup.SecondaryAddress>().future);
        client = aliceClient();
      });

      tearDown(() async => await verbTestsTearDown());

      Future<void> expectRefused(String command, String key) async {
        await send(command, client);

        expect(client.writes.single, startsWith('error:AT0005-'));
        expect(client.closeCount, 1);
        expect(await keyValueStore.exists(key), isFalse);
        expect(await sentTo('@bob'), isEmpty);
      }

      test('A value of 10,230,000 bytes is stored', () async {
        await send('update:$shared ${'a' * bound}', client);

        expect(client.writes.single, matches(RegExp(r'^data:\d+\n@alice@$')));
        expect((await keyValueStore.get(shared))!.data, hasLength(bound));
        expect(await sentTo('@bob'), hasLength(1));
      });

      test('A value of 10,230,001 bytes is refused', () async {
        await expectRefused('update:$shared ${'a' * (bound + 1)}', shared);
      });

      test('The bound is the same for a record shared with nobody', () async {
        await expectRefused('update:$unshared ${'a' * (bound + 1)}', unshared);
      });

      test('A value over the bound in a batch refuses that entry only',
          () async {
        const String other = 'other.wavi@alice';
        await send(
            'batch:${jsonEncode([
                  {'id': 1, 'command': 'update:$unshared ${'a' * (bound + 1)}'},
                  {'id': 2, 'command': 'update:$other v'},
                ])}',
            client);

        final List<dynamic> answers = jsonDecode(client.writes.single
            .substring('data:'.length, client.writes.single.indexOf('\n')));
        expect(answers[0]['response']['error_code'], 'AT0005');
        expect(answers[1]['response']['data'], matches(RegExp(r'^\d+$')));
        expect(client.closeCount, 0);
        expect(await keyValueStore.exists(unshared), isFalse);
        expect(await keyValueStore.exists(other), isTrue);
      });

      final String multiByte = '${'€' * (bound ~/ 3)}a';

      for (final (String form, String command) in [
        ('update:', 'update:$shared $multiByte'),
        (
          'update:json:',
          'update:json:${jsonEncode({
                'atKey': 'big.wavi',
                'sharedBy': '@alice',
                'sharedWith': '@bob',
                'value': multiByte,
                'metadata': Metadata().toJson(),
              })}'
        ),
      ]) {
        test('A value is bounded by its bytes, not its characters ($form)',
            () async {
          expect(utf8.encode(multiByte), hasLength(bound + 1));
          expect(multiByte.length, lessThan(bound));

          await expectRefused(command, shared);
        });
      }
    });
  }
}
