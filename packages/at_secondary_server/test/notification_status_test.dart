import 'dart:async';

import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'atsign_bound_harness.dart';
import 'test_utils.dart';

/// Catalogue: features/notify/notification_status.feature
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await setUpAtSignBound();
    // NOTE delivery to @bob waits, so what is queued for it stays queued.
    when(() => mockSecondaryAddressFinder.findSecondary(bob))
        .thenAnswer((_) => Completer<at_lookup.SecondaryAddress>().future);
  });

  tearDown(() async => await verbTestsTearDown());

  /// What the atServer answers [command] with on [connection].
  Future<String> answer(String command, Connection connection) async {
    connection.writes.clear();
    await send(command, connection);
    return connection.writes.single;
  }

  /// Sends a notification of [key] as @alice's client and returns its id.
  Future<String> sent(String key) async {
    final String answered = await answer('notify:$key', aliceClient());
    expect(answered, startsWith('data:'), reason: 'precondition: notify:');
    return answered.substring('data:'.length).split('\n').first;
  }

  /// A connection authenticated as an enrollment holding only wavi.
  Future<Connection> holdingOnlyWavi() async =>
      Connection(InboundConnectionMetadata()
        ..isAuthenticated = true
        ..authType = AuthType.apkam
        ..enrollmentId = await createAndPersistAnEnrollment(
            'app', 'device', {'wavi': 'rw'}));

  /// Expects [command] to be refused with AT0009, on a connection which stays
  /// open, in words that name the notification [id] only by its id:
  /// [refusal] is what the enrollment may not do with it.
  Future<void> expectRefusedById(
      String command, String id, String refusal) async {
    final Connection connection = await holdingOnlyWavi();

    final String answered = await answer(command, connection);

    expect(answered, startsWith('error:AT0009-'));
    expect(
        answered,
        endsWith(
            ' : Connection with enrollment ID ${connection.metadata.enrollmentId}'
            ' is not authorized to $refusal $id\n@alice@'));
    expect(connection.closeCount, 0);
  }

  group('notify:status needs a login, whether or not the notification exists',
      () {
    for (final (String who, Connection Function() connection) in [
      ('a connection that has not logged in', unauthenticated),
      (
        "another atServer's connection that completed pol",
        () => peer(bob),
      ),
    ]) {
      for (final (String which, Future<String> Function() id) in [
        (
          'the id of a notification @alice sent',
          () => sent('@bob:phone.wavi@alice'),
        ),
        ('an id that names no notification', () async => Uuid().v4()),
      ]) {
        test('$who, $which', () async {
          final String command = 'notify:status:${await id()}';
          final Connection refused = connection();

          final String answered = await answer(command, refused);

          expect(
              answered,
              startsWith('error:AT0401-Exception: Command cannot be executed'
                  ' without auth\n'));
          expect(refused.closeCount, 1);
        });
      }
    }
  });

  test(
      'An enrollment that may not read a notification\'s key is refused in '
      'words that name the notification only by its id', () async {
    final String id = await sent('@bob:secret.buzz@alice');

    await expectRefusedById(
        'notify:status:$id', id, 'read the status of notification');
  });

  test('An enrollment reads the status of a notification whose key it may read',
      () async {
    final String id = await sent('@bob:plan.wavi@alice');

    expect(await answer('notify:status:$id', await holdingOnlyWavi()),
        'data:queued\n@alice@');
  });

  test('An id that names no notification is answered null', () async {
    expect(
        await answer('notify:status:${Uuid().v4()}', await holdingOnlyWavi()),
        'data:null\n@alice@');
  });

  group(
      'notify:fetch and notify:remove of a notification the enrollment may not '
      'read name it only by its id', () {
    for (final (String verb, String refusal) in [
      ('notify:fetch', 'fetch notification'),
      ('notify:remove', 'remove notification'),
    ]) {
      test(verb, () async {
        final String id = await sent('@bob:secret.buzz@alice');

        await expectRefusedById('$verb:$id', id, refusal);
        expect(await notificationManager.get(id), isNotNull);
      });
    }
  });
}
