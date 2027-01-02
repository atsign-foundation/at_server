import 'dart:async';

import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/notification/notification_manager_impl.dart';
import 'package:at_secondary/src/notification/notify_connection_pool.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_remove_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_status_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_verb_handler.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import '../atsign_bound_harness.dart' show Connection, aliceClient;
import '../test_utils.dart';

/// What @alice's atServer does when @bob's atServer answers her notification
/// with a gate refusal.
void main() {
  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('${backend.name}:', () => _testsOn(backend));
  }
}

const String _limitReached = 'error:AT0034-Exception: Quarantine limit reached';

void _testsOn(AtPersistenceBackendId backend) {
  final Duration savedInitialDelay = PerAtSignNotifSender.initialDelay;

  late NotificationManager manager;
  late MockSecondaryAddressFinder directory;

  /// What @bob's atServer answers the notification of a value with;
  /// data:success for a value not listed.
  late Map<String, FutureOr<String>> answers;

  /// The value of each notification @bob's atServer has received, in order.
  late List<String> received;

  /// What the sender to @bob has logged at warning or above.
  late List<String> warnings;

  NotificationManager start() {
    manager = NotificationManager(alice, notifStore,
        NotifyConnectionsPool(directory, mockOutboundConnectionFactory));
    addTearDown(manager.close);
    final PerAtSignNotifSender sender = manager.getPerAtSignNotifSender(bob);
    sender.logger.level = 'warning';
    final StreamSubscription<LogRecord> logs = sender.logger.logger.onRecord
        .where((LogRecord r) => r.level >= Level.WARNING)
        .listen((LogRecord r) => warnings.add(r.message));
    addTearDown(logs.cancel);
    return manager;
  }

  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp(backend: backend);
    // NOTE a notification that is retried holds the next one back for longer
    // than any test waits.
    PerAtSignNotifSender.initialDelay = const Duration(minutes: 1);
    answers = {};
    received = [];
    warnings = [];
    directory = MockSecondaryAddressFinder();
    when(() => directory.findSecondary(bob)).thenAnswer(
        (_) async => at_lookup.SecondaryAddress(bobHost, bobPort));
    when(() => mockOutboundConnection.write(any(that: startsWith('notify:'))))
        .thenAnswer((Invocation i) async {
      final String command = (i.positionalArguments[0] as String).trim();
      final String value = command.substring(command.lastIndexOf(':') + 1);
      received.add(value);
      final String answer = await (answers[value] ?? 'data:success');
      socketOnDataFn('$answer\n$alice@'.codeUnits);
    });
    start();
  });

  tearDown(() async {
    PerAtSignNotifSender.initialDelay = savedInitialDelay;
    await verbTestsTearDown();
  });

  /// Sends [command] to [verb] as @alice's client and returns the answer's
  /// data.
  Future<String> client(AbstractVerbHandler verb, String command) async {
    final Connection connection = aliceClient();
    await verb.process(command, connection);
    final String answer = connection.writes.join().split('\n').first;
    expect(answer, startsWith('data:'));
    return answer.substring('data:'.length);
  }

  Future<String> notify(String value) => client(
      NotifyVerbHandler(keyValueStore, manager),
      'notify:update:$bob:msg.chat$alice:$value');

  Future<String> status(String id) => client(
      NotifyStatusVerbHandler(keyValueStore, manager), 'notify:status:$id');

  /// Waits for [condition], failing after five seconds.
  Future<void> until(FutureOr<bool> Function() condition) async {
    final Stopwatch waited = Stopwatch()..start();
    while (!await condition()) {
      if (waited.elapsed > const Duration(seconds: 5)) {
        fail('timed out; received $received, warnings $warnings');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// The status notification [id] leaves queued for.
  Future<String> settled(String id) async {
    await until(() async => await status(id) != 'queued');
    return status(id);
  }

  test('A sending atServer discards a refused notification at once', () async {
    answers['n11'] = _limitReached;

    final String id = await notify('n11');
    expect(await settled(id), 'refused');
    expect((await notifStore.get(id))!.notificationStatus,
        NotificationStatus.refused);

    expect(await settled(await notify('later')), 'delivered');
    expect(received, ['n11', 'later']);
    expect(
        warnings.single,
        allOf(contains('$bob refused notification $id'),
            contains('$bob:msg.chat$alice'), contains('limit reached')));
  });

  test('A refusal does not hold back the next notification', () async {
    final Completer<String> answer = Completer();
    answers['n11'] = answer.future;

    final String n11 = await notify('n11');
    await until(() => received.isNotEmpty);
    final String n12 = await notify('n12');
    expect(received, ['n11'], reason: 'n12 waits for the answer to n11');
    answer.complete(_limitReached);

    expect(await settled(n12), 'delivered');
    expect(await status(n11), 'refused');
    expect(received, ['n11', 'n12']);
  });

  for (final (String code, String description) in [
    ('AT0033', 'Not accepted'),
    ('AT0034', 'Quarantine limit reached'),
    ('AT0035', 'Too large for quarantine'),
  ]) {
    for (final (String form, String answer) in [
      ('plain', 'error:$code-Exception: $description'),
      (
        'JSON',
        'error:{"errorCode":"$code","errorDescription":"$description"}'
      ),
    ]) {
      test(
          'Given a notification, when the recipient answers $code in the $form'
          ' form, then it is refused and sent once', () async {
        answers['v'] = answer;

        expect(await settled(await notify('v')), 'refused');
        expect(await settled(await notify('later')), 'delivered');
        expect(received, ['v', 'later']);
      });
    }
  }

  for (final (String code, String answer) in [
    ('AT0024', 'error:AT0024-Exception: Server is paused'),
    ('AT0011', 'error:AT0011-Exception: Internal server exception'),
    ('AT0013', 'error:AT0013-Exception: Connection Exception'),
    ('AT9999, a code it does not know', 'error:AT9999-Exception: Unknown'),
  ]) {
    test(
        'Given a notification, when the recipient answers $code, then it is'
        ' sent again and delivered', () async {
      PerAtSignNotifSender.initialDelay = const Duration(milliseconds: 5);
      final Completer<String> first = Completer();
      answers['v'] = first.future;
      final String id = await notify('v');
      await until(() => received.isNotEmpty);
      answers['v'] = 'data:success';
      first.complete(answer);

      expect(await settled(id), 'delivered');
      expect(received, ['v', 'v']);
    });
  }

  test(
      'Given a recipient that refuses every notification, when several are'
      ' queued, then each is sent once, in order', () async {
    final List<String> values = [for (int i = 0; i < 10; i++) 'v$i'];
    for (final String value in values) {
      answers[value] = _limitReached;
    }

    final List<String> ids = [
      for (final String value in values) await notify(value)
    ];

    expect(await settled(ids.last), 'refused');
    expect([for (final String id in ids) await status(id)],
        everyElement('refused'));
    expect(received, values);
  });

  test(
      'Given a refused notification, when the atServer restarts within its'
      ' lifetime, then it is still refused and is not sent again', () async {
    answers['v'] = _limitReached;
    final String id = await notify('v');
    expect(await settled(id), 'refused');

    await manager.close();
    await start().reEnqueueUndelivered();

    expect(await settled(await notify('later')), 'delivered');
    expect(await status(id), 'refused');
    expect(received, ['v', 'later']);
  });

  test(
      'Given a notification removed while it is being sent, when the recipient'
      ' refuses it, then it is not stored again', () async {
    final Completer<String> answer = Completer();
    answers['v'] = answer.future;
    final String id = await notify('v');
    await until(() => received.isNotEmpty);
    await client(
        NotifyRemoveVerbHandler(keyValueStore, manager), 'notify:remove:$id');
    answer.complete(_limitReached);

    expect(await settled(await notify('later')), 'delivered');
    expect(await notifStore.exists(id), isFalse);
  });

  test(
      'Given a recipient that answers pol with AT0033, when a notification is'
      ' sent, then it is retried and delivered', () async {
    PerAtSignNotifSender.initialDelay = const Duration(milliseconds: 5);
    int logins = 0;
    when(() => mockOutboundConnection.write('pol\n')).thenAnswer((_) async {
      socketOnDataFn((++logins == 1
              ? 'error:AT0033-Exception: Not accepted\n@'
              : '$alice@')
          .codeUnits);
    });

    expect(await settled(await notify('v')), 'delivered');
    expect(logins, 2);
    expect(received, ['v']);
  });
}
