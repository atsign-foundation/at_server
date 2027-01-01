import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/caching/cache_manager.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/verb/handler/local_lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/proxy_lookup_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

/// Catalogue: features/lookup/value_reference_not_followed.feature
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async => await verbTestsSetUp());

  tearDown(() async => await verbTestsTearDown());

  Future<void> hold(String key, String value) async =>
      await keyValueStore.put(key, AtData()..data = value);

  LookupVerbHandler lookupHandlerOf(AtCacheManager cacheManager) =>
      LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);

  DummyInboundConnection peer() => DummyInboundConnection()
    ..metadata.isPolAuthenticated = true
    ..metadata.from = true
    ..metadata.fromAtSign = bob;

  DummyInboundConnection client() => DummyInboundConnection()
    ..metadata.isAuthenticated = true
    ..metadata.authType = AuthType.cram;

  group('A stored value beginning atsign:// is answered as it is', () {
    for (final (
          String asker,
          DummyInboundConnection Function() connect,
          String command,
          String scope
        ) in [
      (
        'a peer that has proved itself as @bob by pol',
        peer,
        'lookup:card.wavi@alice',
        '@bob'
      ),
      (
        'a connection that has not authenticated',
        DummyInboundConnection.new,
        'lookup:card.wavi@alice',
        'public'
      ),
      (
        "@alice's authenticated client",
        client,
        'lookup:card.wavi@alice',
        '@alice'
      ),
      (
        "@alice's authenticated client",
        client,
        'llookup:@alice:card.wavi@alice',
        '@alice'
      ),
    ]) {
      for (final bool held in [true, false]) {
        test(
            '$asker sends $command, with phone.wavi@alice '
            '${held ? 'held' : 'not held'}', () async {
          await hold('$scope:card.wavi@alice', 'atsign://phone.wavi@alice');
          if (held) {
            await hold('$scope:phone.wavi@alice', '+44 1234');
            await hold('public:phone.wavi@alice', '+44 1234');
          }
          final DummyInboundConnection connection = connect();
          final handler = command.startsWith('llookup')
              ? LocalLookupVerbHandler(keyValueStore, enMgr)
              : lookupHandlerOf(cacheManager);

          await handler.process(command, connection);

          expect(connection.lastWrittenData,
              startsWith('data:atsign://phone.wavi@alice\n'));
        });
      }
    }
  });

  group(
      "A plookup of another atSign's record gets a value beginning atsign:// "
      'as it is', () {
    for (final bool held in [true, false]) {
      test(
          "@alice's authenticated client sends plookup:card.wavi@bob, with "
          'public:phone.wavi@bob ${held ? 'held' : 'not held'}', () async {
        await hold('public:card.wavi@bob', 'atsign://phone.wavi@bob');
        if (held) {
          await hold('public:phone.wavi@bob', '+44 5678');
        }
        // NOTE @bob's atServer is a second lookup handler, for @bob, over the
        // same store.
        final LookupVerbHandler bobsHandler = lookupHandlerOf(AtCacheManager(
            bob,
            keyValueStore,
            mockOutboundClientManager,
            notificationManager));
        when(() => mockOutboundConnection.write('lookup:all:card.wavi@bob\n'))
            .thenAnswer((_) async {
          final Response answer = await bobsHandler.processInternal(
              'lookup:all:card.wavi@bob', DummyInboundConnection());
          socketOnDataFn('data:${answer.data}\n@'.codeUnits);
        });
        final DummyInboundConnection connection = client();

        await ProxyLookupVerbHandler(
                keyValueStore, mockOutboundClientManager, cacheManager,
                accessLog: atAccessLog)
            .process('plookup:card.wavi@bob', connection);

        expect(connection.lastWrittenData,
            startsWith('data:atsign://phone.wavi@bob\n'));
      });
    }
  });

  test('A value naming a key the client may not look up is answered as it is',
      () async {
    await hold('@alice:card.wavi@alice', 'atsign://item.buzz@alice');
    await hold('@alice:item.buzz@alice', 'shared');
    await hold('public:item.buzz@alice', 'public');
    final DummyInboundConnection connection = client()
      ..metadata.authType = AuthType.apkam
      ..metadata.enrollmentId =
          await createAndPersistAnEnrollment('app', 'device', {'wavi': 'rw'});
    final LookupVerbHandler handler = lookupHandlerOf(cacheManager);

    await expectLater(handler.process('lookup:item.buzz@alice', connection),
        throwsA(isA<UnAuthorizedException>()));
    await handler.process('lookup:card.wavi@alice', connection);

    expect(connection.lastWrittenData,
        startsWith('data:atsign://item.buzz@alice\n'));
  });
}
