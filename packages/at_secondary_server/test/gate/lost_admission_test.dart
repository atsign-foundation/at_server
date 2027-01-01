import 'dart:async';
import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/caching/cache_manager.dart';
import 'package:at_secondary/src/caching/cache_refresh_job.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:at_secondary/src/verb/handler/notify_verb_handler.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import '../test_utils.dart';
import 'peer_exchanges.dart';

/// The closed-namespace scenarios of
/// docs/projects/gatekeeper/features/refusals.feature about cached copies and
/// stored notifications, each under its scenario's title, and what else becomes
/// of the copies this atServer holds when an atSign loses admission.
void main() {
  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('${backend.name}:', () => _testsOn(backend));
  }
}

class _MockKeyStore extends Mock
    implements AtKeyValueStore<String, AtData, AtMetaData?> {}

void _testsOn(AtPersistenceBackendId backend) {
  const String bobsMsg = 'cached:@alice:msg.chat@bob';
  const String carolsMsg = 'cached:@alice:msg.chat@carol';
  const String chucksPic = 'cached:@alice:pic.photos@chuck';
  const String bobsPic = 'cached:@alice:pic.photos@bob';

  setUpAll(() async {
    await verbTestsSetUpAll();
    registerFallbackValue(const KeyPattern());
  });

  setUp(() async {
    await verbTestsSetUp(backend: backend);
    await gate.setDefault(GateDefault.closed);
  });

  tearDown(() async => await verbTestsTearDown());

  Future<void> store(String key, {int? ttr = -1, int? ttb}) =>
      keyValueStore.put(
          key,
          AtData()
            ..data = 'old'
            ..metaData = (AtMetaData()
              ..ttr = ttr
              ..ttb = ttb));

  Future<String?> valueOf(String key) async => await keyValueStore.exists(key)
      ? (await keyValueStore.get(key))?.data
      : null;

  /// Has [other]'s atServer hold its answer to each lookup until [answer]
  /// completes; the returned future completes once it has been asked.
  Future<void> heldLookupOf(Atsign other, Completer<String> answer) {
    final Completer<void> asked = Completer<void>();
    final MockOutboundClient client = MockOutboundClient();
    when(() => mockOutboundClientManager.getClient(other, any(),
            handshakeRequired: any(named: 'handshakeRequired')))
        .thenAnswer((_) async => client);
    when(() => client.lookUp(any(), handshake: any(named: 'handshake')))
        .thenAnswer((_) {
      asked.complete();
      return answer.future;
    });
    return asked.future;
  }

  String newValue() {
    final DateTime now = DateTime.timestamp();
    return 'data:${jsonEncode((AtData()
      ..data = 'new'
      ..metaData = (AtMetaData()
        ..ttr = 1000
        ..createdAt = now
        ..updatedAt = now)).toJson())}';
  }

  test('Stored notifications stay', () async {
    await gate.close('chat', admit: bob);
    await answerTo(bob, 'notify:id:7:@alice:msg.chat@bob');
    await gate.remove('chat', bob);
    final Map<String, dynamic> held =
        jsonDecode((await answerToClient('notify:fetch:7'))!);
    expect(held['id'], '7');
    expect(held['notification'], contains('msg.chat@bob'));
  });

  test('Cached copies go when an atSign is removed from a closed namespace',
      () async {
    await gate.close('chat', admit: bob);
    await store(bobsMsg);
    await gate.remove('chat', bob);
    expect(await keyValueStore.exists(bobsMsg), isFalse);
  });

  test(
      'Switching the default to closed removes cached copies in namespaces'
      ' without a rule', () async {
    await gate.setDefault(GateDefault.ungated);
    await store(chucksPic);
    await gate.setDefault(GateDefault.closed);
    expect(await keyValueStore.exists(chucksPic), isFalse);
  });

  test(
      'Switching the default to closed keeps cached copies from atSigns'
      ' recorded in a namespace without a rule', () async {
    await gate.setDefault(GateDefault.ungated);
    await gate.admit('photos', bob);
    await store(bobsPic);
    await gate.setDefault(GateDefault.closed);
    expect(await keyValueStore.exists(bobsPic), isTrue);
  });

  test(
      'Switching the default to closed keeps cached copies from the atSign-wide'
      ' admitted set', () async {
    await gate.setDefault(GateDefault.ungated);
    await gate.admitEverywhere(bob);
    await store(bobsPic);
    await gate.setDefault(GateDefault.closed);
    expect(await keyValueStore.exists(bobsPic), isTrue);
  });

  test(
      'A cache refresh that completes after admission was lost leaves no cached'
      ' copy', () async {
    await gate.close('chat', admit: bob);
    await createRandomKeyStoreEntry(bob, bobsMsg, keyValueStore,
        commonsMetadata: Metadata(),
        refreshAt: DateTime.timestamp().subtract(const Duration(seconds: 1)));
    final Completer<String> answer = Completer<String>();
    final Future<void> asked = heldLookupOf(bob, answer);
    final Future<Map> refresh =
        AtCacheRefreshJob(alice, cacheManager).refreshNow();
    await asked;
    await gate.remove('chat', bob);
    final int? removed =
        keyValueStore.commitLog!.getLatestCommitEntry(bobsMsg)?.commitId;
    answer.complete(newValue());
    final Map result = await refresh;

    expect(await keyValueStore.exists(bobsMsg), isFalse);
    expect(result['refusedDeleted'], 1);
    expect(keyValueStore.commitLog!.getLatestCommitEntry(bobsMsg)?.commitId,
        removed,
        reason: 'nothing is written and then removed again');
  });

  group('Given "chat" is closed, admitting @bob and @carol', () {
    setUp(() async {
      await gate.close('chat', admit: bob);
      await gate.admit('chat', carol);
    });

    test(
        'when @bob is removed, then the deletion of its copy is committed, for'
        " this atSign's clients to sync", () async {
      await store(bobsMsg);
      await gate.remove('chat', bob);
      expect(keyValueStore.commitLog!.getLatestCommitEntry(bobsMsg)?.operation,
          CommitOp.DELETE);
    });

    test(
        'when @bob is removed, then its public copies, copies from @carol and'
        " this atSign's own records stay", () async {
      final List<String> kept = [
        carolsMsg,
        'cached:public:news.chat@bob',
        'cached:public:publickey@bob',
        '@bob:status.chat@alice',
        'public:status.chat@alice',
        'status.chat@alice',
        'local:status.chat@alice',
      ];
      for (final String key in [...kept, bobsMsg]) {
        await store(key);
      }
      await gate.remove('chat', bob);
      for (final String key in kept) {
        expect(await keyValueStore.exists(key), isTrue, reason: key);
      }
      expect(await keyValueStore.exists(bobsMsg), isFalse);
    });

    test(
        'when @bob is removed, then its copy that is not yet available goes as'
        ' well', () async {
      await store(bobsMsg, ttb: const Duration(hours: 1).inMilliseconds);
      await gate.remove('chat', bob);
      expect(await keyValueStore.exists(bobsMsg), isFalse);
    });

    test('when both are removed at once, then neither has a copy left',
        () async {
      await store(bobsMsg);
      await store(carolsMsg);
      await Future.wait([gate.remove('chat', bob), gate.remove('chat', carol)]);
      expect(await keyValueStore.exists(bobsMsg), isFalse);
      expect(await keyValueStore.exists(carolsMsg), isFalse);
    });

    test(
        'when one copy cannot be deleted, then the change is made and the others'
        ' still go', () async {
      const String stuck = 'cached:@alice:a.chat@bob';
      await store(stuck);
      await store(bobsMsg);
      keyValueStore.preRemoveHooks.add((String key, {bool? skipCommit}) async {
        if (key == stuck) {
          throw StateError('cannot be deleted');
        }
      });
      await gate.remove('chat', bob);
      expect(gate.check('chat', bob), GateVerdict.notAccepted);
      expect(await keyValueStore.exists(stuck), isTrue);
      expect(await keyValueStore.exists(bobsMsg), isFalse);
    });

    test('when several copies go, then other work has its turn between them',
        () async {
      await store('cached:@alice:a.chat@bob');
      await store(bobsMsg);
      int turns = 0;
      final List<int> turnsAtRemoval = [];
      keyValueStore.preRemoveHooks.add((String key, {bool? skipCommit}) async {
        turnsAtRemoval.add(turns);
        Timer.run(() => turns++);
      });
      await gate.remove('chat', bob);
      expect(turnsAtRemoval, [0, 1]);
    });

    test('when the copies cannot be listed, then the change is still made',
        () async {
      final _MockKeyStore unlisted = _MockKeyStore();
      when(() => unlisted.scanKeys(any(), includeExpired: true))
          .thenThrow(DataStoreException('closed'));
      gate.onAdmissionLost = AtCacheManager(
              alice, unlisted, mockOutboundClientManager, notificationManager)
          .deleteCopiesNotReached;
      await gate.remove('chat', bob);
      expect(gate.check('chat', bob), GateVerdict.notAccepted);
    });

    test(
        "when @bob loses admission while a client's lookup of its key is under"
        ' way, then what it fetched is not cached', () async {
      final Completer<String> answer = Completer<String>();
      final Future<void> asked = heldLookupOf(bob, answer);
      final Future<String?> lookup = answerToClient('lookup:msg.chat@bob');
      await asked;
      await gate.remove('chat', bob);
      answer.complete(newValue());
      expect(await lookup, 'new');
      expect(await keyValueStore.exists(bobsMsg), isFalse);
    });

    test(
        'when @carol loses admission while a lookup of a key of @bob is under'
        ' way, then what it fetched is cached', () async {
      await store(carolsMsg);
      final Completer<String> answer = Completer<String>();
      final Future<void> asked = heldLookupOf(bob, answer);
      final Future<String?> lookup = answerToClient('lookup:msg.chat@bob');
      await asked;
      await gate.remove('chat', carol);
      answer.complete(newValue());
      await lookup;
      expect(await valueOf(bobsMsg), 'new');
      expect(await keyValueStore.exists(carolsMsg), isFalse);
    });

    test(
        'when @bob loses admission while its copy is being written, then the'
        ' copy is removed once it is', () async {
      final bool kept = await cacheManager.writeIfReached(bobsMsg, () async {
        await gate.remove('chat', bob);
        await store(bobsMsg);
      });
      expect(kept, isFalse);
      expect(await keyValueStore.exists(bobsMsg), isFalse);
    });

    test(
        'when a public copy from @chuck, who is admitted nowhere, is refreshed,'
        ' then the new value is written', () async {
      const String publicCopy = 'cached:public:news.chat@chuck';
      await store(publicCopy);
      unawaited(heldLookupOf(chuck, Completer<String>()..complete(newValue())));
      expect(await cacheManager.refresh(publicCopy), CopyRefresh.valueChanged);
      expect(await valueOf(publicCopy), 'new');
    });

    group('and a notification from @bob that this atServer has accepted', () {
      late MockNotificationManager delivery;

      setUp(() {
        delivery = MockNotificationManager();
        registerFallbackValue(AtNotificationBuilder().build());
        when(() => delivery.isKeyExists(any())).thenAnswer((_) async => false);
        when(() => delivery.notify(any(),
                ephemeral: any(named: 'ephemeral'),
                reportReceived: any(named: 'reportReceived')))
            .thenAnswer((_) async {});
      });

      test(
          'when @bob loses admission before its value is cached, then it is not'
          ' cached', () async {
        when(() => delivery.notify(any(),
                ephemeral: any(named: 'ephemeral'),
                reportReceived: any(named: 'reportReceived')))
            .thenAnswer((_) => gate.remove('chat', bob));
        await NotifyVerbHandler(keyValueStore, delivery).processInternal(
            'notify:id:1:update:ttr:60000:@alice:msg.chat@bob:v',
            RecordingConnection.ofPeer(bob));
        expect(await keyValueStore.exists(bobsMsg), isFalse);
      });

      test(
          "when @bob loses admission before its copy's metadata is updated, then"
          ' no copy is written', () async {
        final _MockKeyStore found = _MockKeyStore();
        when(() => found.exists(bobsMsg)).thenAnswer((_) async {
          await gate.remove('chat', bob);
          return true;
        });
        await NotifyVerbHandler(found, delivery).processInternal(
            'notify:id:2:update:ttr:60000:@alice:msg.chat@bob',
            RecordingConnection.ofPeer(bob));
        verify(() => found.exists(bobsMsg)).called(1);
        verifyNoMoreInteractions(found);
      });
    });
  });

  group('Given the ungated default and no rule', () {
    setUp(() => gate.setDefault(GateDefault.ungated));

    test(
        'when the gate is changed to refuse nothing, then no copy goes and the'
        ' store is not read', () async {
      await gate.close('chat');
      await store(bobsMsg);
      final _MockKeyStore unread = _MockKeyStore();
      gate.onAdmissionLost = AtCacheManager(
              alice, unread, mockOutboundClientManager, notificationManager)
          .deleteCopiesNotReached;
      await gate.removeRule('chat');
      await gate.setDefault(GateDefault.ungated);
      await gate.remove('chat', bob);
      await gate.removeEverywhere(bob);
      verifyZeroInteractions(unread);
      expect(await keyValueStore.exists(bobsMsg), isTrue);
    });

    test('when a copy is refreshed, then the new value is written', () async {
      await store(bobsMsg);
      unawaited(heldLookupOf(bob, Completer<String>()..complete(newValue())));
      expect(await cacheManager.refresh(bobsMsg), CopyRefresh.valueChanged);
      expect(await valueOf(bobsMsg), 'new');
    });
  });
}
