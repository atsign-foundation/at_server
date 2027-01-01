import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:test/test.dart';

import '../test_utils.dart';
import 'peer_exchanges.dart';

/// The scenarios of docs/projects/gatekeeper/features/rules.feature for closed
/// namespaces and the default whose observable is one atServer's answer to an
/// exchange from another atSign, each under its scenario's title.
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp();
    await gate.setDefault(GateDefault.closed);
  });

  tearDown(() async => await verbTestsTearDown());

  group('A closed namespace refuses an atSign it has not admitted', () {
    for (final String command in [
      'notify:id:1:@alice:msg.chat@chuck',
      'lookup:status.chat@alice',
      'lookup:all:status.chat@alice',
      'lookup:meta:status.chat@alice',
    ]) {
      test(command, () async {
        await gate.close('chat', admit: bob);
        await keyValueStore.put(
            '@chuck:status.chat$alice', AtData()..data = 'for chuck');
        expect(await refusalTo(chuck, command), 'AT0033');
      });
    }
  });

  test('A closed namespace accepts an atSign it has admitted', () async {
    await gate.close('chat', admit: bob);
    expect(
        await answerTo(bob, 'notify:id:2:@alice:msg.chat@bob'), 'data:success');
  });

  test(
      'A notification of a public key from an atSign a closed namespace has not'
      ' admitted is refused', () async {
    await gate.close('chat', admit: bob);
    expect(await refusalTo(chuck, 'notify:id:25:@alice:public:news.chat@chuck'),
        'AT0033');
  });

  test("A notification between @alice's own clients is never gated", () async {
    await gate.close('chat');
    expect(
        await answerOn(
            RecordingConnection.ofOwnClient(), 'notify:@alice:msg.chat@alice'),
        matches(RegExp(r'^[0-9a-f-]{36}$')));
  });

  test('The atSign-wide admitted set does not open a closed namespace',
      () async {
    await gate.close('sshnp', admit: carol);
    await gate.admitEverywhere(bob);
    expect(await refusalTo(bob, 'notify:id:6:@alice:req.sshnp@bob'), 'AT0033');
  });

  test('A rule covers the namespaces beneath it', () async {
    await gate.close('chat', admit: bob);
    expect(await refusalTo(chuck, 'notify:id:8:@alice:msg.group.chat@chuck'),
        'AT0033');
  });

  test('Under the ungated default, a namespace without a rule passes as today',
      () async {
    await gate.setDefault(GateDefault.ungated);
    expect(
        await answerTo(chuck,
            'notify:id:10:update:ttr:60000:@alice:pic.photos@chuck:a value'),
        'data:success');
    expect(
        await keyValueStore.exists('cached:@alice:pic.photos@chuck'), isTrue);
  });

  test('Under the ungated default, namespace-less traffic passes as today',
      () async {
    await gate.setDefault(GateDefault.ungated);
    expect(
        await answerTo(chuck,
            'notify:id:11:update:ttr:3888000:@alice:shared_key@chuck:encrypted'),
        'data:success');
    expect(
        await answerTo(chuck,
            'notify:id:11b:update:ttr:60000:@alice:location@chuck:a value'),
        'data:success');
    expect(await keyValueStore.exists('cached:@alice:location@chuck'), isTrue);
  });

  test('Under the ungated default, a namespace with a rule is gated', () async {
    await gate.setDefault(GateDefault.ungated);
    await gate.close('chat', admit: bob);
    expect(
        await refusalTo(chuck, 'notify:id:12:@alice:msg.chat@chuck'), 'AT0033');
  });

  test('Under the closed default, a namespace without a rule is closed',
      () async {
    expect(await refusalTo(chuck, 'notify:id:13:@alice:pic.photos@chuck'),
        'AT0033');
  });

  test(
      'Under the closed default, a namespace without a rule admits the atSigns'
      ' recorded there', () async {
    await gate.admit('chat', bob);
    expect(await answerTo(bob, 'notify:id:17:@alice:msg.chat@bob'),
        'data:success');
  });

  test('Admissions recorded without a rule cover the namespaces beneath',
      () async {
    await gate.admit('chat', bob);
    expect(await answerTo(bob, 'notify:id:18:@alice:msg.group.chat@bob'),
        'data:success');
  });

  test('Admissions recorded on the namespaces covering a key add up', () async {
    await gate.admit('chat', bob);
    await gate.admit('invitations.chat', dave);
    expect(await answerTo(bob, 'notify:id:19:@alice:inv1.invitations.chat@bob'),
        'data:success');
  });

  test('A rule set beneath admissions recorded above it starts from its own',
      () async {
    await gate.admit('chat', bob);
    await gate.close('invitations.chat');
    expect(
        await refusalTo(bob, 'notify:id:23:@alice:inv1.invitations.chat@bob'),
        'AT0033');
  });

  test(
      'Under the closed default, the atSign-wide admitted set reaches a'
      ' namespace without a rule', () async {
    await gate.admitEverywhere(bob);
    expect(await answerTo(bob, 'notify:id:24:@alice:pic.photos@bob'),
        'data:success');
  });

  test('A rule decides over admissions recorded beneath it', () async {
    await gate.close('chat', admit: carol);
    await gate.admit('invitations.chat', dave);
    expect(
        await refusalTo(dave, 'notify:id:20:@alice:inv1.invitations.chat@dave'),
        'AT0033');
  });

  test(
      'Under the ungated default, admissions recorded beneath a rule leave it'
      ' in force', () async {
    await gate.setDefault(GateDefault.ungated);
    await gate.close('chat', admit: carol);
    await gate.admit('invitations.chat', dave);
    expect(
        await refusalTo(
            chuck, 'notify:id:21:@alice:inv1.invitations.chat@chuck'),
        'AT0033');
  });

  test(
      'Under the closed default, namespace-less traffic follows its own short'
      ' list', () async {
    expect(
        await refusalTo(chuck,
            'notify:id:14:update:ttr:3888000:@alice:shared_key@chuck:encrypted'),
        'AT0033');
  });

  test(
      'Given a connection already open, when its atSign loses admission, then'
      ' its next exchange is refused', () async {
    await gate.close('photos', admit: chuck);
    final RecordingConnection connection = RecordingConnection.ofPeer(chuck);
    expect(await answerOn(connection, 'notify:id:15a:@alice:pic.photos@chuck'),
        'data:success');
    await gate.remove('photos', chuck);
    expect(await refusalOn(connection, 'notify:id:15:@alice:pic.photos@chuck'),
        'AT0033');
  });

  test(
      'The gate decides on the authenticated atSign, not one named in the'
      ' command', () async {
    await gate.close('chat', admit: bob);
    expect(
        await refusalTo(chuck, 'notify:id:16:@alice:msg.chat@bob'), 'AT0009');
  });
}
