import 'dart:async';

import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/notification/notification_manager_impl.dart';
import 'package:at_secondary/src/verb/handler/notify_remove_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

void main() {
  final Duration savedSweepInterval =
      NotificationManager.ephemeralSweepInterval;
  final Duration savedInitialDelay = PerAtSignNotifSender.initialDelay;

  late NotificationManager nm;

  /// The first attempt to reach @bob's atServer, which the test ends.
  late Completer<OutboundClient> firstAttempt;
  late bool attempted;

  setUp(() async {
    await verbTestsSetUp();
    inboundConnection.metadata
      ..isAuthenticated = true
      ..authType = AuthType.cram;
    NotificationManager.ephemeralSweepInterval =
        const Duration(milliseconds: 10);
    PerAtSignNotifSender.initialDelay = const Duration(milliseconds: 5);

    final finder = MockSecondaryAddressFinder();
    when(() => finder.findSecondary(bob)).thenAnswer(
        (_) async => at_lookup.SecondaryAddress('bob.example.com', 1234));
    final client = MockOutboundClient();
    when(() => client.notify(any())).thenAnswer((_) async => 'data:success');
    final pool = MockNotifyConnectionsPool();
    when(() => pool.secondaryAddressFinder).thenReturn(finder);
    firstAttempt = Completer<OutboundClient>();
    attempted = false;
    when(() => pool.getOutboundClient(bob)).thenAnswer((_) {
      if (attempted) {
        return Future.value(client);
      }
      attempted = true;
      return firstAttempt.future;
    });
    nm = NotificationManager(alice, notifStore, pool);
  });

  tearDown(() async {
    NotificationManager.ephemeralSweepInterval = savedSweepInterval;
    PerAtSignNotifSender.initialDelay = savedInitialDelay;
    await nm.close();
    await verbTestsTearDown();
  });

  /// Sends [command] as @alice's client and returns the reply.
  Future<String> notify(String command) async =>
      (await NotifyVerbHandler(keyValueStore, nm)
              .processInternal(command, inboundConnection))
          .data!;

  /// Waits, for a bounded time, until [condition] holds.
  Future<void> until(
      FutureOr<bool> Function() condition, String awaited) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!await condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Timed out waiting until $awaited');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Fails the held attempt and waits until the sender has finished with the
  /// notification it was for.
  Future<void> finishFirstDelivery() async {
    // NOTE the sender takes one notification at a time, so this one is
    // reached only after the sender has finished with the one before it.
    final String next = await notify('notify:@bob:next.wavi@alice:v');
    firstAttempt.completeError(Exception('cannot reach @bob\'s atServer'));
    await until(
        () async =>
            (await notifStore.get(next))?.notificationStatus ==
            NotificationStatus.delivered,
        'the next notification, still held, is stored as delivered');
  }

  test(
      'An ephemeral notification that expires before it is delivered is never stored',
      () async {
    final String id =
        await notify('notify:ttln:1000:eph:@bob:phone.wavi@alice:v');
    await until(() => attempted, 'the first delivery attempt has begun');

    await until(() async => await nm.get(id) == null,
        'the expired notification is dropped from memory');
    expect(await notifStore.exists(id), isFalse,
        reason: 'the store does not hold it when it expires');

    await finishFirstDelivery();
    expect(await notifStore.exists(id), isFalse,
        reason: 'the store does not hold it once its delivery has ended');
  });

  test(
      'A notification removed while it is still being delivered is not stored again',
      () async {
    final String id = await notify('notify:ttln:1000:@bob:phone.wavi@alice:v');
    await until(() => attempted, 'the first delivery attempt has begun');
    final AtNotification held = (await nm.get(id))!;
    await NotifyRemoveVerbHandler(keyValueStore, nm)
        .processInternal('notify:remove:$id', inboundConnection);
    expect(await notifStore.exists(id), isFalse,
        reason: 'notify:remove takes it out of the store');

    await until(held.isExpired, 'the notification has expired');

    await finishFirstDelivery();
    expect(await notifStore.exists(id), isFalse,
        reason: 'the store does not hold a removed notification once its '
            'delivery has ended');
  });
}
