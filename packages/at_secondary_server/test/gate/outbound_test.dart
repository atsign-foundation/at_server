import 'dart:async';
import 'dart:io';

import 'package:at_commons/at_commons.dart';
import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/caching/cache_manager.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:at_secondary/src/notification/notification_manager_impl.dart';
import 'package:at_secondary/src/notification/notify_connection_pool.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import '../test_utils.dart';
import 'peer_exchanges.dart';

/// The closed-namespace scenarios of
/// docs/projects/gatekeeper/features/outbound.feature, and those of
/// namespace_less.feature about this atSign's own exchanges, each under its
/// scenario's title, and the other ways those exchanges follow its gate.
void main() {
  final Duration savedInitialDelay = PerAtSignNotifSender.initialDelay;
  final Duration savedMaxDelay = PerAtSignNotifSender.maxDelay;

  /// The notify commands @bob's and @chuck's atServers have received, each
  /// answered data:success.
  late List<String> received;

  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp();
    await gate.setDefault(GateDefault.closed);
    PerAtSignNotifSender.initialDelay = const Duration(milliseconds: 5);
    PerAtSignNotifSender.maxDelay = const Duration(milliseconds: 20);
    received = <String>[];
    for (final Atsign other in [bob, chuck]) {
      when(() => mockSecondaryAddressFinder.findSecondary(other)).thenAnswer(
          (_) async => at_lookup.SecondaryAddress('$other.test', bobPort));
      when(() => mockOutboundConnectionFactory.createOutboundConnection(
              '$other.test', bobPort, other))
          .thenAnswer((_) async => mockOutboundConnection);
    }
    when(() => mockOutboundConnection.write(any(that: startsWith('notify:'))))
        .thenAnswer((Invocation i) async {
      received.add((i.positionalArguments[0] as String).trim());
      socketOnDataFn('data:success\n$alice@'.codeUnits);
    });
  });

  tearDown(() async {
    PerAtSignNotifSender.initialDelay = savedInitialDelay;
    PerAtSignNotifSender.maxDelay = savedMaxDelay;
    await verbTestsTearDown();
  });

  Future<List<AtNotification>> heldFor(Atsign other) async => [
        await for (final AtNotification n in notifStore.iterate())
          if (n.toAtSign == other) n
      ];

  /// The status notification [id] leaves queued for.
  Future<String?> settled(String id) async {
    final Stopwatch waited = Stopwatch()..start();
    String? status;
    do {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      status = await answerToClient('notify:status:$id');
    } while (status == 'queued' && waited.elapsed < const Duration(seconds: 5));
    return status;
  }

  /// Has the connection to [other]'s atServer wait once it is asked for, until
  /// `release` is called.
  ({Future<void> asked, void Function() release}) holdConnectionTo(
      Atsign other) {
    final Completer<void> asked = Completer<void>();
    final Completer<void> released = Completer<void>();
    when(() => mockOutboundConnectionFactory.createOutboundConnection(
        '$other.test', bobPort, other)).thenAnswer((_) async {
      asked.complete();
      await released.future;
      return mockOutboundConnection;
    });
    return (asked: asked.future, release: released.complete);
  }

  /// Expects @alice's atServer to have delivered one notification, of [key],
  /// to [other]'s, and to hold no other for it.
  Future<void> expectDelivered(Atsign other, String key) async {
    final AtNotification n = (await heldFor(other)).single;
    expect(await settled(n.id!), 'delivered');
    expect(received, [
      allOf(startsWith('notify:id:${n.id}:'),
          matches(RegExp('${RegExp.escape(key)}(:|\$)')))
    ]);
  }

  /// Expects nothing to have asked where [other]'s atServer is, or for a
  /// connection to it.
  void expectNoConnectionTo(Atsign other) {
    verifyNever(() => mockSecondaryAddressFinder.findSecondary(other));
    verifyNever(() => mockOutboundConnectionFactory.createOutboundConnection(
        any(), any(), other));
    verifyNever(() => mockOutboundClientManager.getClient(other, any(),
        handshakeRequired: any(named: 'handshakeRequired')));
  }

  /// @chuck's atServer, answering each scan with [answer].
  void chuckAnswersScanWith(String answer) {
    final MockOutboundClient client = MockOutboundClient();
    when(() => client.isHandShakeDone).thenReturn(true);
    when(() => client.scan(
        handshake: any(named: 'handshake'),
        regex: any(named: 'regex'))).thenAnswer((_) async => answer);
    when(() => mockOutboundClientManager.getClient(chuck, any(),
        handshakeRequired: true)).thenAnswer((_) async => client);
  }

  test(
      'A notification to an atSign a closed namespace has not admitted is never'
      ' sent', () async {
    await gate.close('chat', admit: bob);
    expect(await refusalToClient('notify:@chuck:msg.chat@alice'), 'AT0033');
    expect(await notifStore.iterate().isEmpty, isTrue);
    expect(notificationManager.senders, isEmpty);
    expectNoConnectionTo(chuck);
  });

  test(
      'A notification to an atSign a closed namespace has admitted is delivered',
      () async {
    await gate.close('chat', admit: bob);
    final String? id = await answerToClient('notify:@bob:msg.chat@alice');
    expect((await heldFor(bob)).single.id, id);
    await expectDelivered(bob, '@bob:msg.chat@alice');
  });

  test(
      'A notification of a public key to an atSign a closed namespace has not'
      ' admitted is never sent', () async {
    await gate.close('chat', admit: bob);
    expect(await refusalToClient('notify:@chuck:public:news.chat@alice'),
        'AT0033');
    expect(await heldFor(chuck), isEmpty);
    expect(notificationManager.senders, isEmpty);
    expectNoConnectionTo(chuck);
  });

  test(
      'A lookup in a closed namespace of an atSign it has not admitted is never'
      ' sent', () async {
    await gate.close('chat', admit: bob);
    expect(await refusalToClient('lookup:status.chat@chuck'), 'AT0033');
    expectNoConnectionTo(chuck);
  });

  test('An update of a key shared with an admitted atSign is notified as today',
      () async {
    await gate.close('chat', admit: bob);
    expect(
        int.tryParse(
            (await answerToClient('update:@bob:status.chat@alice v'))!),
        isNotNull);
    await expectDelivered(bob, '@bob:status.chat@alice');
  });

  test(
      'A key shared with an atSign the namespace refuses is stored, and not'
      ' notified', () async {
    await gate.close('chat', admit: bob);
    expect(
        int.tryParse(
            (await answerToClient('update:@chuck:status.chat@alice v'))!),
        isNotNull);
    expect((await keyValueStore.get('@chuck:status.chat@alice'))!.data, 'v');
    expect(await notifStore.iterate().isEmpty, isTrue);
    expect(notificationManager.senders, isEmpty);
    expectNoConnectionTo(chuck);
  });

  test('A stored key becomes reachable when its atSign is admitted', () async {
    await gate.close('chat', admit: bob);
    await answerToClient('update:@chuck:status.chat@alice v');
    expect(await refusalTo(chuck, 'lookup:status.chat@alice'), 'AT0033');
    await gate.admit('chat', chuck);
    expect(await answerTo(chuck, 'lookup:status.chat@alice'), 'v');
  });

  test(
      'Under the ungated default, @alice reaches anyone in a namespace without'
      ' a rule', () async {
    await gate.setDefault(GateDefault.ungated);
    await gate.close('chat');
    await answerToClient('notify:@chuck:pic.photos@alice');
    await expectDelivered(chuck, '@chuck:pic.photos@alice');
  });

  group(
      'Under the closed default, @alice reaches only the atSigns the default'
      ' lets in', () {
    setUp(() => gate.admitEverywhere(bob));

    test('@bob', () async {
      await answerToClient('notify:@bob:pic.photos@alice');
      await expectDelivered(bob, '@bob:pic.photos@alice');
    });

    test('@chuck', () async {
      expect(await refusalToClient('notify:@chuck:pic.photos@alice'), 'AT0033');
      expect(await notifStore.iterate().isEmpty, isTrue);
    });
  });

  test(
      "@alice's lookup of a shared key goes out only to an atSign admitted"
      ' somewhere', () async {
    expect(await refusalToClient('lookup:shared_key@dave'), 'AT0033');
    expectNoConnectionTo(dave);
  });

  test(
      "@alice's legacy shared-key copy for an atSign admitted nowhere is stored,"
      ' not notified', () async {
    expect(
        int.tryParse((await answerToClient(
            'update:ttr:3888000:@dave:shared_key@alice encrypted'))!),
        isNotNull);
    expect(await keyValueStore.exists('@dave:shared_key@alice'), isTrue);
    expect(await heldFor(dave), isEmpty);
    expectNoConnectionTo(dave);
  });

  group('Given a closed namespace that does not admit @chuck', () {
    setUp(() => gate.close('chat', admit: bob));

    test(
        'when a client is refused a notification, a lookup or a scan, then its'
        ' connection stays open', () async {
      final connection = RecordingConnection.ofOwnClient();
      for (final String command in [
        'notify:@chuck:msg.chat@alice',
        'lookup:status.chat@chuck',
        'scan:@chuck',
      ]) {
        expect(
            await writtenOn(connection, command), startsWith('error:AT0033-'));
        expect(connection.closed, isFalse, reason: command);
      }
    });

    for (final String command in [
      'notify:@chuck:Msg.CHAT@alice',
      'notify:update:@chuck:msg.group.Chat@alice:v',
      'notify:delete:@chuck:msg.chat@alice',
      'notify:eph:@chuck:msg.chat@alice:v',
      'lookup:Status.CHAT@chuck',
      'lookup:bypassCache:true:status.chat@chuck',
      'lookup:all:status.chat@chuck',
    ]) {
      test('when a client sends $command, then it is not accepted', () async {
        expect(await refusalToClient(command), 'AT0033');
        expect(notificationManager.senders, isEmpty);
        expectNoConnectionTo(chuck);
      });
    }

    test(
        'when keys shared with @bob and @chuck are deleted, then both go and'
        ' only @bob is notified', () async {
      for (final Atsign other in [chuck, bob]) {
        final String key = '$other:status.chat$alice';
        await keyValueStore.put(key, AtData()..data = 'v');
        await answerToClient('delete:$key');
        expect(await keyValueStore.exists(key), isFalse);
      }
      expect(await heldFor(chuck), isEmpty);
      await expectDelivered(bob, '@bob:status.chat@alice');
      expectNoConnectionTo(chuck);
    });

    test(
        'when a client looks up a key of which a copy is cached, then the copy'
        ' is served only for an atSign admitted there', () async {
      for (final Atsign other in [chuck, bob]) {
        await keyValueStore.put(
            'cached:$alice:status.chat$other',
            AtData()
              ..data = 'from $other'
              ..metaData = (AtMetaData()..ttr = -1));
      }
      expect(await answerToClient('lookup:status.chat@bob'), 'from @bob');
      expect(await refusalToClient('lookup:status.chat@chuck'), 'AT0033');
    });

    test(
        "when a cached copy of @chuck's key is refreshed, then it is removed and"
        ' no connection is made', () async {
      const String copy = 'cached:@alice:status.chat@chuck';
      await keyValueStore.put(
          copy,
          AtData()
            ..data = 'v'
            ..metaData = (AtMetaData()..ttr = 1));
      await expectLater(cacheManager.remoteLookUp(copy),
          throwsA(isA<NotAcceptedException>()));
      expect(await cacheManager.refresh(copy), CopyRefresh.refusedDeleted);
      expect(await keyValueStore.exists(copy), isFalse);
      expectNoConnectionTo(chuck);
    });

    test('when a public: key is notified to @bob, then it is delivered',
        () async {
      await answerToClient('notify:@bob:public:news.chat@alice');
      await expectDelivered(bob, 'public:news.chat@alice');
    });

    test(
        "when a client looks up @chuck's public key with plookup, then it is"
        ' answered', () async {
      await keyValueStore.put(
          'cached:public:news.chat@chuck',
          AtData()
            ..data = 'news'
            ..metaData = (AtMetaData()..ttr = -1));
      expect(await answerToClient('plookup:news.chat@chuck'), 'news');

      final String fresh = SecondaryUtil.prepareResponseData(
          'all',
          AtData()
            ..data = 'fresh'
            ..metaData = (AtMetaData()
              ..ttr = -1
              ..createdAt = DateTime.timestamp()
              ..updatedAt = DateTime.timestamp()),
          key: 'public:news.chat@chuck')!;
      final MockOutboundClient client = MockOutboundClient();
      when(() => client.lookUp('all:news.chat@chuck', handshake: false))
          .thenAnswer((_) async => 'data:$fresh');
      when(() => mockOutboundClientManager.getClient(chuck, any(),
          handshakeRequired: false)).thenAnswer((_) async => client);
      expect(await answerToClient('plookup:bypassCache:true:news.chat@chuck'),
          'fresh');
    });
  });

  group('Given @chuck is admitted in photos and not in chat', () {
    setUp(() async {
      await gate.close('chat', admit: bob);
      await gate.close('photos', admit: chuck);
    });

    test(
        'when a client scans @chuck, then it is answered only the keys in'
        ' photos', () async {
      chuckAnswersScanWith(
          'data:["status.chat@chuck","pic.Photos@chuck","location@chuck"]');
      expect(await answerToClient('scan:@chuck'), 'data:["pic.Photos@chuck"]');
    });

    test(
        "when @chuck's answer to a scan names another owner, then it is judged"
        ' on @chuck', () async {
      chuckAnswersScanWith('data:["msg.chat@bob","pic.photos@chuck"]');
      expect(await answerToClient('scan:@chuck'), 'data:["pic.photos@chuck"]');
    });

    for (final String answer in ['data:{"a":1}', 'data:null', 'data:[']) {
      test(
          "when @chuck's answer to a scan is not a list of keys, then none of"
          ' it is passed on: $answer', () async {
        chuckAnswersScanWith(answer);
        await expectLater(
            answerToClient('scan:@chuck'), throwsA(isA<AtConnectException>()));
      });
    }
  });

  test(
      'A remote scan of an atSign @alice may reach in no namespace is never'
      ' sent', () async {
    await gate.close('chat', admit: bob);
    expect(await refusalToClient('scan:@chuck'), 'AT0033');
    expectNoConnectionTo(chuck);
  });

  for (final String answer in [
    'data:["status.chat@chuck", "location@chuck"]',
    'data:['
  ]) {
    test(
        "Given a gate with no rule, when a client scans an atSign, then that"
        " atServer's answer is passed on as it came: $answer", () async {
      await gate.setDefault(GateDefault.ungated);
      chuckAnswersScanWith(answer);
      expect(await answerToClient('scan:@chuck'), answer);
    });
  }

  test(
      "Given a notification for @bob waiting for a connection to @bob's atServer,"
      ' when @bob loses admission, then it ends as refused, is never sent, and'
      ' the next one is delivered', () async {
    await gate.close('chat', admit: bob);
    await gate.close('photos', admit: bob);
    final held = holdConnectionTo(bob);
    final String id = (await answerToClient('notify:@bob:msg.chat@alice'))!;
    await held.asked;
    await gate.remove('chat', bob);
    expect(await answerToClient('notify:status:$id'), 'queued');
    held.release();

    expect(await settled(id), 'refused');
    final String next =
        (await answerToClient('notify:@bob:pic.photos@alice'))!;
    expect(await settled(next), 'delivered');
    expect(received, [startsWith('notify:id:$next:')]);
  });

  group('Given a notification for @bob queued and not yet delivered', () {
    late String id;
    late int attempts;
    late bool bobAnswers;

    setUp(() async {
      await gate.close('chat', admit: bob);
      await gate.close('photos', admit: bob);
      attempts = 0;
      bobAnswers = false;
      when(() => mockOutboundConnectionFactory.createOutboundConnection(
          '$bob.test', bobPort, bob)).thenAnswer((_) async {
        attempts++;
        if (!bobAnswers) {
          throw const SocketException('connection refused');
        }
        return mockOutboundConnection;
      });
      id = (await answerToClient('notify:@bob:msg.chat@alice'))!;
      while (attempts < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(await answerToClient('notify:status:$id'), 'queued');
    });

    test('A queued notification is checked again at delivery', () async {
      await gate.remove('chat', bob);
      bobAnswers = true;
      final String next =
          (await answerToClient('notify:@bob:pic.photos@alice'))!;
      expect(await settled(next), 'delivered');
      expect(received, [startsWith('notify:id:$next:')]);
      expect(await answerToClient('notify:status:$id'), 'refused');
    });

    test(
        'when @bob loses admission, then the notification ends as refused and'
        ' is not sent after a restart', () async {
      await gate.remove('chat', bob);
      expect(await settled(id), 'refused');
      expect((await notifStore.get(id))!.notificationStatus,
          NotificationStatus.refused);

      await gate.admit('chat', bob);
      bobAnswers = true;
      await notificationManager.reEnqueueUndelivered();
      final String next =
          (await answerToClient('notify:@bob:pic.photos@alice'))!;
      expect(await settled(next), 'delivered');
      expect(received, [startsWith('notify:id:$next:')]);
    });

    test(
        'when @bob loses admission while the atServer is stopped, then the'
        ' notification is not sent once it starts', () async {
      await notificationManager.close();
      await gate.remove('chat', bob);
      bobAnswers = true;
      final int before = attempts;
      notificationManager = NotificationManager(
          alice,
          notifStore,
          NotifyConnectionsPool(
              mockSecondaryAddressFinder, mockOutboundConnectionFactory));
      await notificationManager.reEnqueueUndelivered();
      expect(await settled(id), 'refused');
      expect(received, isEmpty);
      expect(attempts, before);
    });

    test('when @bob keeps admission, then the notification is delivered',
        () async {
      await gate.remove('photos', bob);
      bobAnswers = true;
      expect(await settled(id), 'delivered');
      expect(received, [startsWith('notify:id:$id:')]);
    });
  });
}
