import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:test/test.dart';

import '../test_utils.dart';
import 'peer_exchanges.dart';

/// The scenarios of docs/projects/gatekeeper/features/refusals.feature that
/// one atServer's answer to another proves, each under its scenario's title,
/// and where the gate's answer comes among the others.
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp();
    await gate.setDefault(GateDefault.closed);
  });

  tearDown(() async => await verbTestsTearDown());

  Future<List<String?>> storedIds() async =>
      [await for (final n in notifStore.iterate()) n.id];

  test('A gate refusal leaves the connection open', () async {
    await gate.close('chat');
    final connection = RecordingConnection.ofPeer(chuck);
    for (final String command in [
      'notify:id:13:@alice:msg.chat@chuck',
      'lookup:status.chat@alice',
    ]) {
      expect(await writtenOn(connection, command), startsWith('error:AT0033-'));
      expect(connection.closed, isFalse, reason: command);
    }
  });

  group('Given each of the three gate refusals', () {
    for (final (Exception refusal, String code) in [
      (NotAcceptedException('m'), 'AT0033'),
      (QuarantineLimitException('m'), 'AT0034'),
      (QuarantineSizeException('m'), 'AT0035'),
    ]) {
      test('when $code is answered, then the connection stays open', () async {
        final connection = RecordingConnection.ofPeer(chuck);
        await GlobalExceptionHandler.getInstance()
            .handle(refusal, atConnection: connection);
        expect(connection.lastWrittenData, startsWith('error:$code-'));
        expect(connection.closed, isFalse);
      });
    }
  });

  test('Keys shared with an atSign that loses admission stay', () async {
    await gate.close('chat', admit: bob);
    await keyValueStore.put('@bob:status.chat$alice', AtData()..data = 'v');
    await gate.remove('chat', bob);
    expect(await keyValueStore.exists('@bob:status.chat$alice'), isTrue);
    expect(await refusalTo(bob, 'lookup:status.chat@alice'), 'AT0033');
  });

  test('A refused notification resent after its sender is admitted is accepted',
      () async {
    await gate.close('chat');
    const String command = 'notify:id:30:@alice:msg.chat@chuck';
    expect(await refusalTo(chuck, command), 'AT0033');
    await gate.admit('chat', chuck);
    expect(await answerTo(chuck, command), 'data:success');
    expect(await storedIds(), ['30']);
  });

  test('Each retry of a refused notification is refused, and stores nothing',
      () async {
    await gate.close('chat');
    for (int attempt = 1; attempt <= 3; attempt++) {
      expect(
          await refusalTo(
              chuck, 'notify:id:31:update:ttr:60000:@alice:msg.chat@chuck:v'),
          'AT0033');
    }
    expect(await storedIds(), isEmpty);
    expect(await keyValueStore.exists('cached:@alice:msg.chat@chuck'), isFalse);
  });

  group('Given an atSign the gate does not accept', () {
    setUp(() => gate.close('chat', admit: chuck));

    test(
        'when it sends a notification id held here, then it is answered as for'
        ' one that is not', () async {
      const String held = 'notify:id:40:@alice:msg.chat@chuck';
      expect(await answerTo(chuck, held), 'data:success');
      await gate.remove('chat', chuck);
      final RecordingConnection connection = RecordingConnection.ofPeer(chuck);
      final String? heldAnswer = await writtenOn(connection, held);
      expect(heldAnswer, startsWith('error:AT0033-'));
      expect(await writtenOn(connection, 'notify:id:41:@alice:msg.chat@chuck'),
          heldAnswer);
    });

    test(
        'when it looks up a key held here, then it is answered as for one that'
        ' is not', () async {
      await gate.remove('chat', chuck);
      await keyValueStore.put('@chuck:held.chat$alice', AtData()..data = 'v');
      final RecordingConnection connection = RecordingConnection.ofPeer(chuck);
      final String? heldAnswer =
          await writtenOn(connection, 'lookup:held.chat@alice');
      expect(heldAnswer, startsWith('error:AT0033-'));
      expect(
          await writtenOn(connection, 'lookup:absent.chat@alice'), heldAnswer);
    });

    test(
        'when its notification has a key too long to cache or has expired,'
        ' then the gate answers', () async {
      await gate.remove('chat', chuck);
      for (final String command in [
        'notify:id:42:update:ttr:60000:@alice:${'a' * 250}.chat@chuck:v',
        'notify:id:43:update:eAtn:2020-01-01T00:00:00.000Z:@alice:msg.chat@chuck:v',
      ]) {
        expect(await refusalTo(chuck, command), 'AT0033', reason: command);
      }
    });
  });

  group('Given the gate accepts nothing from an atSign', () {
    for (final (String what, String command) in [
      ('a text', 'notify:id:50:messageType:text:@alice:hello'),
      ('a malformed key', 'notify:id:51:@alice:x#y.chat@chuck'),
      ('a reserved namespace', 'notify:id:52:@alice:x.__manage@chuck'),
    ]) {
      test(
          'when it sends $what, then it is dropped and answered data:success,'
          ' whatever the gate', () async {
        expect(await answerTo(chuck, command), 'data:success');
        expect(await storedIds(), isEmpty);
      });
    }

    for (final String command in [
      'lookup:@chuck:status.chat@alice',
      'lookup:status.chat@bob',
    ]) {
      test(
          'when it sends $command, then it is refused with AT0009 and the'
          ' connection closed, whatever the gate', () async {
        final RecordingConnection connection =
            RecordingConnection.ofPeer(chuck);
        expect(
            await writtenOn(connection, command), startsWith('error:AT0009:'));
        expect(connection.closed, isTrue);
      });
    }
  });
}
