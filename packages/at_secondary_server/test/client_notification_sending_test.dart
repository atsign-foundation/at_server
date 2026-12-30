import 'dart:async';
import 'dart:io';

import 'package:at_commons/at_commons.dart';
import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/notification/notification_manager_impl.dart';
import 'package:at_secondary/src/notification/notify_connection_pool.dart';
import 'package:at_secondary/src/telemetry/notification_telemetry.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_status_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_verb_handler.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart' show Connection, aliceClient;
import 'test_utils.dart';

/// How @alice's atServer sends the notifications her client issues with
/// notify:.
void main() {
  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('${backend.name}:', () => _testsOn(backend));
  }
}

void _testsOn(AtPersistenceBackendId backend) {
  final Duration savedInitialDelay = PerAtSignNotifSender.initialDelay;
  final Duration savedMaxDelay = PerAtSignNotifSender.maxDelay;

  late _AtDirectory directory;
  late NotificationManager manager;

  /// Whether each connection attempt to @bob's atServer succeeds, given its
  /// number, from 1.
  late bool Function(int attempt) bobAccepts;
  late int connectionAttempts;

  /// The notify commands @bob's atServer has received, each answered
  /// data:success.
  late List<String> received;

  /// What the sender to @bob has logged at warning or above.
  late List<String> warnings;

  /// Starts a notification manager, on the store the last one used unless
  /// given another.
  NotificationManager start(
      {AtNotificationKeystore? store, NotificationTelemetry? telemetry}) {
    manager = NotificationManager(alice, store ?? notifStore,
        NotifyConnectionsPool(directory, mockOutboundConnectionFactory),
        telemetry: telemetry);
    addTearDown(manager.close);
    final PerAtSignNotifSender sender = manager.getPerAtSignNotifSender(bob);
    sender.logger.level = 'warning';
    final StreamSubscription<LogRecord> logs =
        sender.logger.logger.onRecord.listen((LogRecord r) {
      if (r.level >= Level.WARNING) {
        warnings.add(r.message);
      }
    });
    addTearDown(logs.cancel);
    return manager;
  }

  setUpAll(() async {
    await verbTestsSetUpAll();
    registerFallbackValue(AtNotificationBuilder().build());
  });

  setUp(() async {
    await verbTestsSetUp(backend: backend);
    PerAtSignNotifSender.initialDelay = const Duration(milliseconds: 5);
    PerAtSignNotifSender.maxDelay = const Duration(milliseconds: 20);
    directory = _AtDirectory();
    bobAccepts = (_) => true;
    connectionAttempts = 0;
    received = <String>[];
    warnings = <String>[];
    when(() => mockOutboundConnectionFactory.createOutboundConnection(
        bobHost, bobPort, bob)).thenAnswer((_) async {
      if (!bobAccepts(++connectionAttempts)) {
        throw const SocketException('connection refused');
      }
      return mockOutboundConnection;
    });
    when(() => mockOutboundConnection.write(any(that: startsWith('notify:'))))
        .thenAnswer((Invocation i) async {
      received.add((i.positionalArguments[0] as String).trim());
      socketOnDataFn('data:success\n$alice@'.codeUnits);
    });
    start();
  });

  tearDown(() async {
    PerAtSignNotifSender.initialDelay = savedInitialDelay;
    PerAtSignNotifSender.maxDelay = savedMaxDelay;
    await verbTestsTearDown();
  });

  /// Sends [command] to [verb] as alice's client and returns the answer's
  /// data.
  Future<String> client(AbstractVerbHandler verb, String command) async {
    final Connection connection = aliceClient();
    await verb.process(command, connection);
    final String answer = connection.writes.join().split('\n').first;
    expect(answer, startsWith('data:'));
    return answer.substring('data:'.length);
  }

  Future<String> notify(String command) =>
      client(NotifyVerbHandler(keyValueStore, manager), command);

  Future<String> status(String id) => client(
      NotifyStatusVerbHandler(keyValueStore, manager), 'notify:status:$id');

  /// Waits for [condition], for at most five seconds.
  Future<void> until(FutureOr<bool> Function() condition) async {
    final Stopwatch waited = Stopwatch()..start();
    while (!await condition() && waited.elapsed < const Duration(seconds: 5)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// The status notification [id] leaves queued for.
  Future<String> settled(String id) async {
    await until(() async => await status(id) != 'queued');
    return status(id);
  }

  /// The value each notification @bob's atServer received carried.
  List<String> values() =>
      [for (final String c in received) c.substring(c.lastIndexOf(':') + 1)];

  /// Issues v2 and then v3, created at different milliseconds, and returns
  /// their ids.
  Future<(String, String)> notifyTwice() async {
    final String v2 = await notify('notify:update:$bob:phone.wavi$alice:v2');
    final DateTime created = (await manager.get(v2))!.notificationDateTime!;
    await until(() =>
        DateTime.now().millisecondsSinceEpoch > created.millisecondsSinceEpoch);
    return (v2, await notify('notify:update:$bob:phone.wavi$alice:v3'));
  }

  test(
      'A notification a client issues itself is not ended when the atDirectory'
      ' cannot be reached', () async {
    bobAccepts = (int attempt) => attempt > 1;
    final RootServerConnectivityException unreachable =
        RootServerConnectivityException('atDirectory unreachable');
    directory.failures = {2: unreachable, 3: unreachable, 4: unreachable};

    final String id = await notify('notify:update:$bob:phone.wavi$alice:v2');

    expect(await settled(id), 'delivered');
    expect(directory.questions, 5);
    expect(received, [
      allOf(startsWith('notify:id:$id:update:'),
          endsWith(':$bob:phone.wavi$alice:v2'))
    ]);
    expect(connectionAttempts, 2,
        reason: 'the attempt between failed at the atDirectory');
    expect(warnings.where((String w) => w.contains(id)), [
      allOf(contains('to $bob failed'), contains('connection refused'),
          contains('atDirectory unreachable'))
    ]);
  });

  test(
      'Given a notification that an attempt failed to send, when the'
      ' atDirectory answers that its recipient is not found, then it ends as'
      ' errored and is not sent again', () async {
    bobAccepts = (int attempt) => attempt > 1;
    directory.failures = {
      2: SecondaryNotFoundException('No entry in atDirectory for bob'),
    };

    final String id = await notify('notify:update:$bob:phone.wavi$alice:v2');
    expect(await settled(id), 'errored');
    expect((await notifStore.get(id))!.notificationStatus,
        NotificationStatus.errored);
    expect(warnings, ['no such atSign $bob - giving up on $id']);

    final String later =
        await notify('notify:update:$bob:email.wavi$alice:later');
    expect(await settled(later), 'delivered');
    expect(received, [startsWith('notify:id:$later:')]);
  });

  test(
      'Given an atDirectory that fails from the first attempt, when a'
      ' notification is retried, then one warning names it, its recipient and'
      ' the failure', () async {
    final RootServerConnectivityException unreachable =
        RootServerConnectivityException('atDirectory unreachable');
    directory.failures = {for (int i = 1; i <= 4; i++) i: unreachable};

    final String id = await notify('notify:update:$bob:phone.wavi$alice:v2');
    expect(await settled(id), 'delivered');

    expect(directory.questions, 5);
    expect(warnings, [
      allOf(contains('notification $id to $bob failed'),
          contains('atDirectory unreachable'))
    ]);
  });

  test('A notification a client issues itself still expires', () async {
    bobAccepts = (_) => false;

    final String id =
        await notify('notify:update:ttln:500:ttr:-1:$bob:phone.wavi$alice:v2');
    expect(await status(id), 'queued');
    expect(await settled(id), 'expired');
    await until(() async =>
        (await notifStore.get(id))!.notificationStatus !=
        NotificationStatus.queued);
    expect((await notifStore.get(id))!.notificationStatus,
        NotificationStatus.expired);
    expect(connectionAttempts, greaterThan(1));
    final Matcher dropped = allOf(contains('expired'), contains(id),
        contains('$bob:phone.wavi$alice'), contains('to $bob'));
    expect(warnings.where((String w) => w.contains('expired')), [dropped]);

    bobAccepts = (_) => true;
    final String later =
        await notify('notify:update:$bob:email.wavi$alice:later');
    expect(await settled(later), 'delivered');
    expect(received, [startsWith('notify:id:$later:')]);
  });

  test(
      'Given two notifications of one record delivered after the atDirectory'
      ' failed, when the atServer restarts within their lifetime, then neither'
      ' is sent again', () async {
    bobAccepts = (int attempt) => attempt > 1;
    directory.failures = {
      2: RootServerConnectivityException('atDirectory unreachable'),
    };
    final (_, String v3) = await notifyTwice();
    expect(await settled(v3), 'delivered');
    expect(values(), ['v2', 'v3']);

    await manager.close();
    await start().reEnqueueUndelivered();
    final String after =
        await notify('notify:update:$bob:email.wavi$alice:after');
    expect(await settled(after), 'delivered');

    expect(values(), ['v2', 'v3', 'after']);
  });

  test(
      'Given two notifications of one record held up by the atDirectory, when'
      ' the atServer restarts within their lifetime, then each is sent once,'
      ' the older first', () async {
    directory.failure =
        RootServerConnectivityException('atDirectory unreachable');
    final (_, String v3) = await notifyTwice();
    await until(() => directory.questions >= 2);
    expect(received, isEmpty);

    await manager.close();
    directory.failure = null;
    await start().reEnqueueUndelivered();
    expect(await settled(v3), 'delivered');

    expect(values(), ['v2', 'v3']);
  });
}

/// An atDirectory that knows @bob's atServer but fails when told to.
class _AtDirectory implements at_lookup.SecondaryAddressFinder {
  int questions = 0;

  /// What each question fails with, by its number, from 1.
  Map<int, AtException> failures = {};

  /// What every question fails with while this is not null.
  AtException? failure;

  @override
  Future<at_lookup.SecondaryAddress> findSecondary(String atSign,
      {Duration? timeout}) async {
    final AtException? failed = failures[++questions] ?? failure;
    if (failed != null) {
      throw failed;
    }
    return at_lookup.SecondaryAddress(bobHost, bobPort);
  }
}
