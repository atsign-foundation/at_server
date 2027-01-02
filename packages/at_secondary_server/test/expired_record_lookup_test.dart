import 'package:at_commons/at_commons.dart' show SecondaryNotFoundException;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/caching/cache_manager.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/proxy_lookup_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'test_utils.dart';

/// Catalogue: features/lookup/expired_record_lookup.feature
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  final DateTime tenMinutesAgo =
      DateTime.timestamp().subtract(const Duration(minutes: 10));
  final DateTime tenMinutesAhead =
      DateTime.timestamp().add(const Duration(minutes: 10));

  /// Stores [key] with the value 42, available from [availableAt] and
  /// expiring at [expiresAt].
  Future<void> hold(String key,
      {DateTime? availableAt, DateTime? expiresAt}) async {
    await keyValueStore.put(
        key,
        AtData()
          ..data = '42'
          ..metaData = (AtMetaData()
            ..availableAt = availableAt
            ..expiresAt = expiresAt));
    final AtData held = (await keyValueStore.get(key))!;
    expect(held.metaData!.availableAt?.isAfter(DateTime.timestamp()) ?? false,
        availableAt != null,
        reason: 'the ttb of $key, when it has one, has not passed');
    expect(held.metaData!.expiresAt?.isBefore(DateTime.timestamp()) ?? false,
        expiresAt != null,
        reason: 'the ttl of $key, when it has one, has passed');
  }

  Future<String> answerTo(String command, Connection connection) async {
    await send(command, connection);
    return connection.writes.last;
  }

  /// Expects [command] to be answered AT0015 naming [key], in the words a
  /// record never stored is answered with, on a connection left open and with
  /// the record still stored.
  Future<void> expectAnsweredAsNotStored(
      Connection Function() connect, String command, String key) async {
    final String name = key.split(':').last.split('@').first;
    final String absent = key.replaceFirst('$name@', 'absent@');
    expect(await keyValueStore.exists(absent), isFalse, reason: absent);
    final String neverStored =
        await answerTo(command.replaceFirst('$name@', 'absent@'), connect());
    final Connection connection = connect();

    final String answer = await answerTo(command, connection);

    expect(
        answer,
        allOf(startsWith('error:AT0015-'),
            contains(': $key does not exist in keystore\n')));
    expect(answer, neverStored.replaceFirst(absent, key));
    expect(connection.closeCount, 0);
    expect((await keyValueStore.get(key))?.data, '42',
        reason: 'the atServer has not removed $key');
  }

  Connection peerBob() => peer(bob);

  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('on ${backend.name}:', () {
      setUp(() async {
        await verbTestsSetUp(backend: backend);
        atDirectory = MockSecondaryAddressFinder();
        when(() => atDirectory.findSecondary(any()))
            .thenThrow(SecondaryNotFoundException('no entry'));
        serve(alice);
        for (final String key in [
          'public:offer@alice',
          '@alice:note@alice',
          '@bob:gift@alice',
          'cached:@alice:tip@bob',
        ]) {
          await hold(key, expiresAt: tenMinutesAgo);
        }
      });

      tearDown(() async => await verbTestsTearDown());

      group('The owner\'s client looks up an expired record on its atServer',
          () {
        for (final (String command, String key) in [
          ('llookup:public:offer@alice', 'public:offer@alice'),
          ('llookup:meta:public:offer@alice', 'public:offer@alice'),
          ('llookup:all:public:offer@alice', 'public:offer@alice'),
          ('llookup:cached:@alice:tip@bob', 'cached:@alice:tip@bob'),
          ('lookup:note@alice', '@alice:note@alice'),
          ('lookup:meta:note@alice', '@alice:note@alice'),
          ('lookup:all:note@alice', '@alice:note@alice'),
        ]) {
          test(command,
              () => expectAnsweredAsNotStored(aliceClient, command, key));
        }
      });

      test(
          'A peer that has proved itself by pol looks up an expired record shared with it',
          () => expectAnsweredAsNotStored(
              peerBob, 'lookup:gift@alice', '@bob:gift@alice'));

      test(
          'A connection that has not authenticated looks up an expired public record',
          () => expectAnsweredAsNotStored(
              unauthenticated, 'lookup:offer@alice', 'public:offer@alice'));

      group(
          'Another Atsign\'s client looks up an expired record through its own atServer',
          () {
        /// What [handler], one of @bob's atServer's, answers @bob's
        /// authenticated client's [command] with.
        Future<String> bobIsAnswered(
            AbstractVerbHandler handler, String command) async {
          final Connection client = aliceClient();
          try {
            await handler.process(command, client);
          } on Exception catch (e) {
            await GlobalExceptionHandler.getInstance()
                .handle(e, atConnection: client);
          }
          return client.writes.last;
        }

        late AtCacheManager bobsCopies;

        setUp(() {
          bobsCopies = AtCacheManager(bob, keyValueStore,
              mockOutboundClientManager, notificationManager);
        });

        /// Has @bob's atServer reach @alice's, which answers [asked] on a
        /// connection from [connect].
        void reachAlice(
            String asked, bool handshake, Connection Function() connect) {
          // NOTE the harness's outbound client is named for @bob; here it
          // carries @bob's atServer's lookups to @alice's.
          when(() => mockOutboundClientManager.getClient(alice, any(),
              handshakeRequired: handshake)).thenAnswer((_) async {
            final client = handshake
                ? outboundClientWithHandshake
                : outboundClientWithoutHandshake;
            await client.connect();
            return client;
          });
          when(() => mockOutboundConnection.write('lookup:all:$asked\n'))
              .thenAnswer((_) async => socketOnDataFn(
                  (await answerTo('lookup:all:$asked', connect())).codeUnits));
        }

        test('lookup:gift@alice', () async {
          reachAlice('gift@alice', true, peerBob);
          final handler = LookupVerbHandler(
              keyValueStore, mockOutboundClientManager, bobsCopies, enMgr,
              accessLog: atAccessLog);

          expect(await bobIsAnswered(handler, 'lookup:gift@alice'),
              startsWith('error:AT0015-'));
          verify(() => mockOutboundConnection.write('lookup:all:gift@alice\n'))
              .called(1);
        });

        test('plookup:offer@alice', () async {
          reachAlice('offer@alice', false, unauthenticated);
          final handler = ProxyLookupVerbHandler(
              keyValueStore, mockOutboundClientManager, bobsCopies,
              accessLog: atAccessLog);

          expect(await bobIsAnswered(handler, 'plookup:offer@alice'),
              startsWith('error:AT0015-'));
          verify(() => mockOutboundConnection.write('lookup:all:offer@alice\n'))
              .called(1);
        });
      });

      test(
          'The answer is the same before and after the atServer removes the expired record',
          () async {
        for (final (Connection Function() connect, String command, String key)
            in [
          (aliceClient, 'llookup:public:offer@alice', 'public:offer@alice'),
          (aliceClient, 'lookup:note@alice', '@alice:note@alice'),
          (peerBob, 'lookup:gift@alice', '@bob:gift@alice'),
          (unauthenticated, 'lookup:offer@alice', 'public:offer@alice'),
          (
            aliceClient,
            'llookup:cached:@alice:tip@bob',
            'cached:@alice:tip@bob'
          ),
        ]) {
          await hold(key, expiresAt: tenMinutesAgo);
          final String before = await answerTo(command, connect());
          expect(before, contains('AT0015'), reason: command);

          await atServer.runHousekeepingSweep();

          expect(await keyValueStore.exists(key), isFalse, reason: key);
          expect(await answerTo(command, connect()), before, reason: command);
        }
      });

      group(
          'A record whose ttl has passed and whose ttb has not is answered as one that is not stored',
          () {
        setUp(() async {
          for (final String key in [
            'public:unborn@alice',
            '@bob:unborn@alice'
          ]) {
            await hold(key,
                availableAt: tenMinutesAhead, expiresAt: tenMinutesAgo);
          }
        });

        for (final (
              String asker,
              Connection Function() connect,
              String command,
              String key
            ) in [
          (
            '@alice\'s client has authenticated',
            aliceClient,
            'llookup:public:unborn@alice',
            'public:unborn@alice'
          ),
          (
            '@alice\'s client has authenticated',
            aliceClient,
            'lookup:public:unborn@alice',
            'public:unborn@alice'
          ),
          (
            'a peer that has proved itself as @bob by pol',
            peerBob,
            'lookup:unborn@alice',
            '@bob:unborn@alice'
          ),
          (
            'a connection that has not authenticated',
            unauthenticated,
            'lookup:unborn@alice',
            'public:unborn@alice'
          ),
        ]) {
          test('$asker, $command',
              () => expectAnsweredAsNotStored(connect, command, key));
        }
      });

      group(
          'An llookup, or a lookup by anyone but the owner, of a record whose ttb has not passed is answered data:null',
          () {
        setUp(() async {
          for (final String key in ['public:soon@alice', '@bob:soon@alice']) {
            await hold(key, availableAt: tenMinutesAhead);
          }
        });

        for (final (String asker, Connection Function() connect, String command)
            in [
          (
            '@alice\'s client has authenticated',
            aliceClient,
            'llookup:public:soon@alice'
          ),
          (
            'a peer that has proved itself as @bob by pol',
            peerBob,
            'lookup:soon@alice'
          ),
          (
            'a connection that has not authenticated',
            unauthenticated,
            'lookup:soon@alice'
          ),
        ]) {
          test('$asker, $command', () async {
            expect(
                await answerTo(command, connect()), startsWith('data:null\n'));
          });
        }
      });

      group('Given a record of the owner\'s whose ttb has not passed', () {
        test('when its client looks it up, then it is answered the value',
            () async {
          await hold('@alice:later@alice', availableAt: tenMinutesAhead);

          expect(await answerTo('lookup:later@alice', aliceClient()),
              startsWith('data:42\n'));
        });
      });

      group('Given an enrollment limited to the wavi namespace', () {
        test(
            'when its client looks up an expired record outside wavi, then it'
            ' is refused as for a record never stored', () async {
          final String id = await createAndPersistAnEnrollment(
              'app', 'device', {'wavi': 'rw'});
          Connection enrolled() => aliceClient()
            ..metadata.authType = AuthType.apkam
            ..metadata.enrollmentId = id;
          await hold('@alice:gone.buzz@alice', expiresAt: tenMinutesAgo);

          for (final String verb in ['llookup:@alice:', 'lookup:']) {
            final String gone =
                await answerTo('${verb}gone.buzz@alice', enrolled());
            expect(gone, startsWith('error:AT0009-'), reason: verb);
            expect(gone.replaceAll('gone.buzz', 'absent.buzz'),
                await answerTo('${verb}absent.buzz@alice', enrolled()),
                reason: verb);
          }
        });
      });

      group('Given an expired record looked up in capitals', () {
        test(
            'when its client sends llookup, then the AT0015 names the key in'
            ' lower case', () async {
          expect(
              await answerTo('llookup:public:Offer@alice', aliceClient()),
              allOf(
                  startsWith('error:AT0015-'),
                  contains(
                      ': public:offer@alice does not exist in keystore\n')));
        });
      });
    });
  }

  group('Given a record whose expiresAt is the current millisecond', () {
    test('when asked, then it is active and has not expired', () {
      late bool expired;
      late bool active;
      late int instant;
      // NOTE both answers are taken within the millisecond they are about.
      do {
        instant = DateTime.now().millisecondsSinceEpoch;
        final AtMetaData metaData = AtMetaData()
          ..expiresAt =
              DateTime.fromMillisecondsSinceEpoch(instant, isUtc: true);
        expired = SecondaryUtil.hasExpired(metaData);
        active = SecondaryUtil.isActiveKey(AtData()..metaData = metaData);
      } while (DateTime.now().millisecondsSinceEpoch != instant);

      expect(expired, isFalse);
      expect(active, isTrue, reason: 'a record is active until it has expired');
    });
  });
}
