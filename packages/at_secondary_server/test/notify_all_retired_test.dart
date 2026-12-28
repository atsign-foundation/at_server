import 'dart:convert';

import 'package:at_secondary/src/connection/inbound/inbound_message_listener.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'test_utils.dart';

/// Catalogue: features/notify/notify_all_retired.feature
void main() {
  const String refusal =
      'notify:all is no longer supported: send notify: to each recipient';
  const String refusedToAlice = 'error:AT0003-Invalid syntax : $refusal\n'
      '@alice@';
  const String refusedToPeer = 'error:AT0003-Exception: $refusal\n@';
  const String notifySyntax = 'Invalid syntax. e.g notify:@colin:key@kevin';

  /// Delivers [command] to [connection] as bytes, through the listener that
  /// reads an inbound connection.
  Future<void> arrive(String command, Connection connection) async {
    InboundMessageListener(connection).listen(
        (String command, InboundConnection c) async =>
            await send(command, c as Connection));
    connection.socket.addData('$command\n');
    await pumpEventQueue();
  }

  setUpAll(() async => await verbTestsSetUpAll());
  setUp(() async => await setUpAtSignBound());
  tearDown(() async => await verbTestsTearDown());

  group('notify:all is retired', () {
    for (final (
          String who,
          String owner,
          Connection Function() connected,
          String answer,
          String notify
        ) in [
      (
        "@alice's authenticated client",
        '@alice',
        aliceClient,
        refusedToAlice,
        'notify:@carol:phone.wavi@alice:v'
      ),
      (
        "@bob's atServer, which has completed pol",
        '@bob',
        () => peer(bob),
        refusedToPeer,
        'notify:@alice:phone.wavi@bob:v'
      ),
    ]) {
      test('$who, $owner', () async {
        final Connection connection = connected();
        final List<Object?> before = await footprint();

        await send(
            'notify:all:@alice,@carol:phone.wavi$owner:v', connection);

        expect(connection.writes, [answer]);
        expect(await footprint(), before);
        expectNothingLookedUp();
        expect(connection.closeCount, 0);

        await send(notify, connection);

        expect(connection.writes.last, startsWith('data:'));
        expect(await footprint(), isNot(before),
            reason: 'control: a notify: on this connection is stored');
      });
    }
  });

  group('notify:all is refused, whatever follows it:', () {
    for (final (String name, String command) in [
      ('no value', 'notify:all:@bob:phone.wavi@alice'),
      ('a delete', 'notify:all:delete:@bob:phone.wavi@alice'),
      ('a text', 'notify:all:messageType:text:@bob,@carol:hello'),
      ('a ttr that is no number', 'notify:all:ttr:x:@bob:phone.wavi@alice:v'),
      ('a reserved namespace', 'notify:all:@bob:x.__manage@alice:v'),
      (
        'a value of a million characters',
        'notify:all:@bob:phone.wavi@alice:${'v' * 1000000}'
      ),
    ]) {
      test(name, () async {
        final Connection client = aliceClient();
        final Connection bobAtServer = peer(bob);
        final List<Object?> before = await footprint();

        await send(command, client);
        await send(command, bobAtServer);

        expect(client.writes, [refusedToAlice]);
        expect(bobAtServer.writes, [refusedToPeer]);
        expect(await footprint(), before);
        expectNothingLookedUp();
        expect(client.closeCount, 0);
        expect(bobAtServer.closeCount, 0);
      });
    }
  });

  test('notify:all before login is answered as any notify before login',
      () async {
    final Connection all = unauthenticated();
    final Connection one = unauthenticated();
    final List<Object?> before = await footprint();

    await arrive('notify:all:@bob:phone.wavi@alice:v', all);
    await arrive('notify:@bob:phone.wavi@alice:v', one);

    expect(all.writes,
        ['error:AT0401-Exception: Command cannot be executed without auth\n@']);
    expect(one.writes, all.writes);
    expect(all.closeCount, 0);
    expect(one.closeCount, 0);
    expect(await footprint(), before);
    expectNothingLookedUp();
  });

  group('Only notify:all itself is retired', () {
    for (final (String command, String reason) in [
      ('notify:all', refusal),
      ('notify:all:', refusal),
      ('notify:all:@bob:phone.wavi@alice:v', refusal),
      ('notify:allergies.wavi@alice:v', notifySyntax),
    ]) {
      test(command, () async {
        final Connection client = aliceClient();
        final Connection bobAtServer = peer(bob);
        final List<Object?> before = await footprint();

        await send(command, client);
        await send(command, bobAtServer);

        expect(
            client.writes, ['error:AT0003-Invalid syntax : $reason\n@alice@']);
        expect(bobAtServer.writes, ['error:AT0003-Exception: $reason\n@']);
        expect(await footprint(), before);
        expectNothingLookedUp();
        expect(client.closeCount, 0);
        expect(bobAtServer.closeCount, 0);
      });
    }
  });

  group('info lists notify.all as Retired', () {
    for (final String verb in ['info', 'info:brief']) {
      test(verb, () async {
        final Connection client = aliceClient();

        await send(verb, client);

        final String answer = client.writes.single;
        final List features = jsonDecode(
            answer.substring('data:'.length, answer.indexOf('\n')))['features'];
        // FROZEN: the name and status a client reads to learn notify:all is
        // refused.
        expect(features.where((f) => f['name'] == 'notify.all').single['status'],
            'Retired');
      });
    }
  });
}
