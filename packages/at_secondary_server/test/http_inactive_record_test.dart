import 'package:at_base2e15/at_base2e15.dart';
import 'package:at_commons/at_commons.dart' show Metadata;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/server/http_request_handler.dart';
import 'package:test/test.dart';

import 'http_request_test.dart' show FakeHttpRequest;
import 'test_utils.dart';

/// Catalogue: features/http/inactive_record.feature
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  Future<(int, String)> httpGet(String path) async {
    final FakeHttpRequest request =
        FakeHttpRequest('GET', Uri.parse('https://alice.atservers.swarm$path'));
    await AtServerHttpRequestHandler(alice, keyValueStore, enMgr)
        .handle(request);
    return (request.response.statusCode, request.response.bodyAsString);
  }

  /// Stores public:[name]@alice with [value], available from [availableAt]
  /// and expiring at [expiresAt].
  Future<void> hold(String name, String value,
      {DateTime? availableAt, DateTime? expiresAt, bool binary = false}) async {
    final AtMetaData metaData =
        AtMetaData.fromCommonsMetadata(Metadata()..isBinary = binary, alice)
          ..availableAt = availableAt
          ..expiresAt = expiresAt;
    await keyValueStore.put(
        'public:$name$alice',
        AtData()
          ..data = value
          ..metaData = metaData);
  }

  final DateTime tenMinutesAhead =
      DateTime.timestamp().add(const Duration(minutes: 10));
  final DateTime tenMinutesAgo =
      DateTime.timestamp().subtract(const Duration(minutes: 10));

  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group(
        'Given @alice\'s atServer, on ${backend.name}, holds public:soon@alice'
        ' with the value 42 and a ttb that has not passed', () {
      setUp(() async {
        await verbTestsSetUp(backend: backend);
        await hold('soon', '42', availableAt: tenMinutesAhead);
      });

      tearDown(() async => await verbTestsTearDown());

      for (final String query in ['', '?at_rt=meta', '?at_rt=all']) {
        test(
            'when an HTTP client sends GET /soon$query, then it is answered'
            ' 404 with body 404 Not Found, as GET /absent$query is', () async {
          final (int, String) neverStored = await httpGet('/absent$query');
          expect(neverStored, (404, '404 Not Found'));

          expect(await httpGet('/soon$query'), neverStored);
          expect((await keyValueStore.get('public:soon$alice'))?.data, '42',
              reason: 'the record stays in the store');
        });
      }

      test(
          'when the record is binary and an HTTP client sends GET /logo.png,'
          ' then it is answered 404 with body 404 Not Found', () async {
        await hold('logo.png', Base2e15.encode([1, 2, 3]),
            availableAt: tenMinutesAhead, binary: true);

        expect(await httpGet('/logo.png'), (404, '404 Not Found'));
      });
    });

    group(
        'Given @alice\'s atServer, on ${backend.name}, holds'
        ' public:offer@alice, whose ttl has passed, and has not removed it',
        () {
      setUp(() async {
        await verbTestsSetUp(backend: backend);
        await hold('offer', '42', expiresAt: tenMinutesAgo);
      });

      tearDown(() async => await verbTestsTearDown());

      for (final String query in ['', '?at_rt=meta', '?at_rt=all']) {
        test(
            'when an HTTP client sends GET /offer$query, then it is answered'
            ' 404 with body 404 Not Found, as GET /absent$query is', () async {
          final (int, String) neverStored = await httpGet('/absent$query');
          expect(neverStored, (404, '404 Not Found'));

          expect(await httpGet('/offer$query'), neverStored);
          expect((await keyValueStore.get('public:offer$alice'))?.data, '42',
              reason: 'the record stays in the store');
        });
      }
    });

    group(
        'Given @alice\'s atServer, on ${backend.name}, holds public records'
        ' whose ttb has passed or that have none', () {
      setUp(() async {
        await verbTestsSetUp(backend: backend);
        await hold('born', '42', availableAt: tenMinutesAgo);
        await hold('plain', '42');
        await hold('lasting', '42', expiresAt: tenMinutesAhead);
      });

      tearDown(() async => await verbTestsTearDown());

      for (final String name in ['born', 'plain', 'lasting']) {
        test(
            'when an HTTP client sends GET /$name, then it is answered 200'
            ' with body 42', () async {
          expect(await httpGet('/$name'), (200, '42'));
        });
      }
    });
  }
}
