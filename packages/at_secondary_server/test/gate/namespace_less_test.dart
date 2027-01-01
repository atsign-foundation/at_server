import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:at_secondary/src/verb/handler/pol_verb_handler.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import '../test_utils.dart';
import 'peer_exchanges.dart';

/// The scenarios of docs/projects/gatekeeper/features/namespace_less.feature
/// whose observable is one atServer's answer to an exchange from another
/// atSign, each under its scenario's title.
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp();
    await gate.setDefault(GateDefault.closed);
  });

  tearDown(() async => await verbTestsTearDown());

  test('Admissions recorded beneath a rule do not count as admitted somewhere',
      () async {
    await gate.close('chat', admit: carol);
    await gate.admit('invitations.chat', dave);
    await keyValueStore.put('@dave:shared_key$alice', AtData()..data = 'key');
    expect(await refusalTo(dave, 'lookup:shared_key@alice'), 'AT0033');
  });

  group('An atSign admitted somewhere may look up the shared key', () {
    for (final String command in [
      'lookup:shared_key@alice',
      'lookup:all:shared_key@alice',
    ]) {
      test(command, () async {
        await gate.close('chat', admit: dave);
        await keyValueStore.put(
            '@dave:shared_key$alice', AtData()..data = 'the shared key');
        expect(await answerTo(dave, command), contains('the shared key'));
      });
    }
  });

  test('An atSign admitted only atSign-wide may look up the shared key',
      () async {
    await gate.admitEverywhere(dave);
    await keyValueStore.put(
        '@dave:shared_key$alice', AtData()..data = 'the shared key');
    expect(await answerTo(dave, 'lookup:shared_key@alice'), 'the shared key');
  });

  test(
      'Given an atSign admitted nowhere, when it looks up the shared key, then'
      ' it is not accepted', () async {
    await gate.close('chat', admit: dave);
    await keyValueStore.put('@chuck:shared_key$alice', AtData()..data = 'key');
    expect(await refusalTo(chuck, 'lookup:shared_key@alice'), 'AT0033');
  });

  test("An admitted atSign's shared-key notification is cached", () async {
    await gate.close('chat', admit: dave);
    expect(
        await answerTo(dave,
            'notify:id:1:update:ttr:3888000:@alice:shared_key@dave:encrypted'),
        'data:success');
    expect(await keyValueStore.exists('cached:@alice:shared_key@dave'), isTrue);
  });

  test("An admitted atSign's shared-key delete removes the cached copy",
      () async {
    await gate.close('chat', admit: dave);
    await keyValueStore.put(
        'cached:@alice:shared_key@dave',
        AtData()
          ..data = 'encrypted'
          ..metaData = (AtMetaData()..isCascade = true));
    expect(
        await answerTo(dave,
            'notify:id:2:delete:ttr:3888000:ccd:true:@alice:shared_key@dave'),
        'data:success');
    expect(
        await keyValueStore.exists('cached:@alice:shared_key@dave'), isFalse);
  });

  test(
      'Given an atSign admitted nowhere, when it notifies its shared key, then'
      ' it is not accepted and nothing is cached', () async {
    await gate.close('chat', admit: dave);
    expect(
        await refusalTo(chuck,
            'notify:id:3:update:ttr:3888000:@alice:shared_key@chuck:encrypted'),
        'AT0033');
    expect(
        await keyValueStore.exists('cached:@alice:shared_key@chuck'), isFalse);
  });

  test(
      "A shared-key notification for another atSign's key is refused, even"
      ' from an admitted atSign', () async {
    await gate.close('chat', admit: chuck);
    await keyValueStore.put(
        'cached:@alice:shared_key@dave', AtData()..data = 'earlier');
    expect(
        await refusalTo(chuck,
            'notify:id:7:update:ttr:3888000:@alice:shared_key@dave:encrypted'),
        'AT0009');
    expect((await keyValueStore.get('cached:@alice:shared_key@dave'))!.data,
        'earlier');
  });

  test(
      'Any other namespace-less key is refused in a notification, even from an'
      ' admitted atSign', () async {
    await gate.close('chat', admit: dave);
    expect(
        await refusalTo(
            dave, 'notify:id:6:update:ttr:60000:@alice:location@dave:a value'),
        'AT0033');
    expect(await keyValueStore.exists('cached:@alice:location@dave'), isFalse);
  });

  test(
      'Any other namespace-less key is refused in a lookup, even for an'
      ' admitted atSign', () async {
    await gate.close('chat', admit: dave);
    await keyValueStore.put('@dave:location$alice', AtData()..data = 'here');
    expect(await refusalTo(dave, 'lookup:location@alice'), 'AT0033');
  });

  test('A cached shared key goes when its atSign is admitted nowhere any more',
      () async {
    await gate.close('chat', admit: dave);
    await keyValueStore.put(
        'cached:@alice:shared_key@dave',
        AtData()
          ..data = 'encrypted'
          ..metaData = (AtMetaData()..ttr = -1));
    await gate.remove('chat', dave);
    expect(
        await keyValueStore.exists('cached:@alice:shared_key@dave'), isFalse);
  });

  test('Authentication is never gated', () async {
    const String challenge = 'the challenge';
    const String session = '_6b1d0c4e-7a2f-4c8e-9d35-2f1a8b4c6e90';
    final connection = RecordingConnection.ofPeer(bob)
      ..metadata.isPolAuthenticated = false
      ..metadata.sessionID = session;
    await keyValueStore.put('public:$session$bob', AtData()..data = challenge);
    final String signed = base64Encode(bobServerSigningKeypair.privateKey
        .createSHA256Signature(utf8.encode(challenge)));
    when(() => mockOutboundConnection.write('lookup:$session$bob\n'))
        .thenAnswer(
            (_) async => socketOnDataFn('data:$signed\n$alice@'.codeUnits));
    when(() => mockOutboundConnection.write('lookup:signing_publickey$bob\n'))
        .thenAnswer((_) async => socketOnDataFn(
            'data:${bobServerSigningKeypair.publicKey}\n$alice@'.codeUnits));

    final Response response = await PolVerbHandler(
            keyValueStore, mockOutboundClientManager, cacheManager,
            accessLog: atAccessLog)
        .processInternal('pol', connection);

    expect(response.data, 'pol:@bob@');
    expect(connection.metadata.isPolAuthenticated, isTrue);
  });

  test(
      'Given an atSign admitted somewhere, when it notifies a public key named'
      ' shared_key, then it is not accepted as the shared key is', () async {
    await gate.close('chat', admit: dave);
    expect(
        await refusalTo(
            dave, 'notify:id:8:update:@alice:public:shared_key@dave:v'),
        'AT0033');
  });
}
