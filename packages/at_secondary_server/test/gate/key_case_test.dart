import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:test/test.dart';

import '../test_utils.dart';
import 'peer_exchanges.dart';

/// The gate matches a key as the keystore does: whatever case it is named in,
/// and a dot at the end of its name kept.
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp();
    await gate.close('chat', admit: bob);
  });

  tearDown(() async => await verbTestsTearDown());

  group('Given a closed namespace under the ungated default', () {
    for (final String command in [
      'lookup:Status.CHAT@alice',
      'lookup:all:Status.CHAT@alice',
      'lookup:meta:Status.CHAT@alice',
      'notify:id:1:@alice:msg.Chat@chuck',
      'notify:id:1:@alice:msg.group.CHAT@chuck',
      'notify:id:1:@alice:public:msg.Chat@chuck',
    ]) {
      test(
          'when an atSign not admitted names a key in it in another case, then'
          ' it is not accepted: $command', () async {
        await keyValueStore.put(
            '@chuck:status.chat$alice', AtData()..data = 'v');
        expect(await refusalTo(chuck, command), 'AT0033');
      });
    }

    test(
        'when an admitted atSign names a key in it in another case, then it is'
        ' answered', () async {
      await keyValueStore.put('@bob:status.chat$alice', AtData()..data = 'v');
      expect(await answerTo(bob, 'lookup:Status.CHAT@alice'), 'v');
    });

    test(
        'when an atSign not admitted looks up a key whose name ends in a dot,'
        ' then it is answered that key, which is not in the namespace',
        () async {
      await keyValueStore.put(
          '@chuck:status.chat$alice', AtData()..data = 'in chat');
      await keyValueStore.put(
          '@chuck:status.chat.$alice', AtData()..data = 'not in chat');
      expect(await answerTo(chuck, 'lookup:status.chat.@alice'), 'not in chat');
    });
  });

  test(
      'Given the closed default, when an atSign names a key whose name ends in a'
      ' dot, then its admission in the namespace before the dot does not count',
      () async {
    await gate.setDefault(GateDefault.closed);
    await keyValueStore.put('@bob:status.chat.$alice', AtData()..data = 'v');
    expect(await refusalTo(bob, 'lookup:status.chat.@alice'), 'AT0033');
    expect(
        await refusalTo(bob, 'notify:id:1:@alice:msg.chat.@bob'), 'AT0033');
  });

  test(
      'Given the closed default, when an atSign admitted somewhere names the'
      ' shared key in another case, then it is answered', () async {
    await gate.setDefault(GateDefault.closed);
    await keyValueStore.put('@bob:shared_key$alice', AtData()..data = 'key');
    expect(await answerTo(bob, 'lookup:Shared_KEY@alice'), 'key');
  });
}
