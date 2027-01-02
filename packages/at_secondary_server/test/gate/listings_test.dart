import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:test/test.dart';

import '../test_utils.dart';
import 'peer_exchanges.dart';

/// What the scan and notify:list of an atSign's atServer are answered: what
/// lies in namespaces where the atSign is admitted and, when it is admitted in
/// any, its shared key.
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async => await verbTestsSetUp());

  tearDown(() async => await verbTestsTearDown());

  Future<void> bobAdmittedInChatAndNotInInvitations() async {
    await gate.setDefault(GateDefault.closed);
    await gate.close('chat', admit: bob);
    await gate.close('invitations.chat');
  }

  Future<List<dynamic>> scannedBy(Atsign other) async =>
      jsonDecode((await answerTo(other, 'scan'))!);

  Future<List<dynamic>> idsListedTo(Atsign other) async => [
        for (final n in jsonDecode((await answerTo(other, 'notify:list'))!))
          n['id']
      ];

  Future<void> sent(Map<String, String> keysById) async {
    for (final MapEntry(key: id, value: key) in keysById.entries) {
      await notifStore.put(
          id,
          (AtNotificationBuilder()
                ..id = id
                ..fromAtSign = '$alice'
                ..toAtSign = '$bob'
                ..notification = key
                ..type = NotificationType.sent
                ..opType = OperationType.update)
              .build());
    }
  }

  test(
      'Given an atSign admitted in one namespace and not in another, when it'
      ' scans, then it is answered only what the first holds', () async {
    await bobAdmittedInChatAndNotInInvitations();
    for (final String key in ['status.chat', 'profile.invitations.chat']) {
      await keyValueStore.put('@bob:$key$alice', AtData()..data = 'v');
    }
    expect(await scannedBy(bob), ['status.chat$alice']);
  });

  test('A scan from an atSign admitted nowhere answers an empty list',
      () async {
    await bobAdmittedInChatAndNotInInvitations();
    await keyValueStore.put(
        '@dave:profile.invitations.chat$alice', AtData()..data = 'v');
    expect(await scannedBy(dave), isEmpty);
  });

  test(
      'Given an atSign admitted in one namespace and not in another, when it'
      ' lists notifications, then it is answered only those in the first',
      () async {
    await bobAdmittedInChatAndNotInInvitations();
    await sent({
      's1': '@bob:msg.chat$alice',
      's2': '@bob:inv.invitations.chat$alice',
      's3': 'public:news.photos$alice',
    });
    expect(await idsListedTo(bob), ['s1']);
  });

  group('Given the ungated default and no rule', () {
    test('when an atSign scans, then it is answered every key shared with it',
        () async {
      for (final String key in ['status.chat', 'location', 'shared_key']) {
        await keyValueStore.put('@bob:$key$alice', AtData()..data = 'v');
      }
      expect(
          await scannedBy(bob),
          unorderedEquals(
              ['status.chat$alice', 'location$alice', 'shared_key$alice']));
    });

    test(
        'when an atSign lists notifications, then it is answered every one sent'
        ' to it', () async {
      await sent({
        's1': '@bob:msg.chat$alice',
        's2': '@bob:location$alice',
        's3': 'public:news.photos$alice',
      });
      expect(await idsListedTo(bob), unorderedEquals(['s1', 's2', 's3']));
    });
  });

  group('Given a shared key and another key with no namespace', () {
    setUp(() async {
      await gate.setDefault(GateDefault.closed);
      for (final String key in ['shared_key', 'location']) {
        await keyValueStore.put('@bob:$key$alice', AtData()..data = 'v');
      }
      await sent({
        's1': '@bob:shared_key$alice',
        's2': '@bob:location$alice',
      });
    });

    test(
        'when an atSign admitted nowhere scans or lists notifications, then it'
        ' is answered neither', () async {
      expect(await scannedBy(bob), isEmpty);
      expect(await idsListedTo(bob), isEmpty);
    });

    test(
        'when an atSign admitted in any namespace scans or lists notifications,'
        ' then it is answered the shared key alone', () async {
      await gate.admit('chat', bob);
      expect(await scannedBy(bob), ['shared_key$alice']);
      expect(await idsListedTo(bob), ['s1']);
    });
  });
}
