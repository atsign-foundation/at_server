import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/caching/cache_refresh_job.dart';
import 'package:at_secondary/src/verb/handler/lookup_verb_handler.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import '../atsign_bound_harness.dart' show aliceClient;
import '../test_utils.dart';

/// What @alice's atServer does with a cached copy when @bob's atServer answers
/// its lookup with a gate refusal.
void main() {
  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('${backend.name}:', () => _testsOn(backend));
  }
}

void _testsOn(AtPersistenceBackendId backend) {
  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async => await verbTestsSetUp(backend: backend));

  tearDown(() async => await verbTestsTearDown());

  /// Has @bob's atServer answer a lookup of [key] with [code].
  void bobAnswers(String key, String code) =>
      when(() => mockOutboundConnection.write('lookup:all:$key\n')).thenAnswer(
          (_) async =>
              socketOnDataFn('error:$code-Exception: refused\n$bob@'.codeUnits));

  /// Stores a copy as [name], due for refresh unless [ttr] is -1.
  Future<void> cache(String name, {int? ttr}) async {
    await createRandomKeyStoreEntry(bob, name, keyValueStore,
        commonsMetadata: Metadata()..ttr = ttr,
        refreshAt: ttr == -1
            ? null
            : DateTime.now().toUtc().subtract(const Duration(seconds: 1)));
  }

  Future<Map> refresh() => AtCacheRefreshJob(alice, cacheManager).refreshNow();

  Future<void> lookup(String command) =>
      LookupVerbHandler(
              keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
              accessLog: atAccessLog)
          .process(command, aliceClient());

  test('A refused cache refresh removes the cached copy', () async {
    await cache('cached:$alice:status.chat$bob');
    await cache('cached:$alice:other.wavi$bob');
    bobAnswers('status.chat$bob', 'AT0033');

    final Map result = await refresh();

    expect(await keyValueStore.exists('cached:$alice:status.chat$bob'), isFalse);
    expect(result['refusedDeleted'], 1);
    expect(await keyValueStore.exists('cached:$alice:other.wavi$bob'), isTrue);
    expect(result['exceptionFromRemote'], 1);
  });

  for (final String code in ['AT0034', 'AT0035']) {
    test(
        "Given a copy due for refresh, when @bob's atServer answers $code, then"
        ' the copy stays', () async {
      await cache('cached:$alice:status.chat$bob');
      bobAnswers('status.chat$bob', code);

      final Map result = await refresh();

      expect(
          await keyValueStore.exists('cached:$alice:status.chat$bob'), isTrue);
      expect(result['refusedDeleted'], 0);
      expect(result['exceptionFromRemote'], 1);
    });
  }

  test(
      'Given a copy past its refresh time, when a client looks it up and'
      " @bob's atServer answers AT0033, then the copy is removed", () async {
    await cache('cached:$alice:status.chat$bob');
    bobAnswers('status.chat$bob', 'AT0033');

    await expectLater(lookup('lookup:status.chat$bob'),
        throwsA(isA<NotAcceptedException>()));

    expect(await keyValueStore.exists('cached:$alice:status.chat$bob'), isFalse);
  });

  test(
      'Given a copy that never needs a refresh, when a client looks it up past'
      " the cache and @bob's atServer answers AT0033, then the copy is removed",
      () async {
    await cache('cached:$alice:status.chat$bob', ttr: -1);
    bobAnswers('status.chat$bob', 'AT0033');

    await expectLater(lookup('lookup:bypassCache:true:status.chat$bob'),
        throwsA(isA<NotAcceptedException>()));

    expect(await keyValueStore.exists('cached:$alice:status.chat$bob'), isFalse);
  });

  test(
      "Given @bob's encryption public key is cached, when a lookup of it is"
      ' answered AT0033, then the copy stays', () async {
    final String copy = 'cached:public:publickey$bob';
    await cache(copy, ttr: -1);
    bobAnswers('publickey$bob', 'AT0033');

    await expectLater(cacheManager.remoteLookUp(copy, maintainCache: true),
        throwsA(isA<NotAcceptedException>()));

    expect(await keyValueStore.exists(copy), isTrue);
  });
}
