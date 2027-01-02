import 'dart:convert';

import 'package:at_demo_data/at_demo_data.dart';
import 'package:at_functional_test/conf/config_util.dart';
import 'package:at_functional_test/connection/outbound_connection_wrapper.dart';
import 'package:at_functional_test/utils/auth_utils.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'batch_harness.dart';

/// Catalogue: features/batch/batch_abort_on_failure.feature
void main() {
  final String atSign =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignName'];
  final String host =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignUrl'];
  final int port =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignPort'];

  /// Connections opened by a test, closed in tearDown.
  final List<OutboundConnectionFactory> open = closedInTearDown();

  /// A connection to [atSign]'s atServer.
  Future<OutboundConnectionFactory> connect() async {
    final c = await OutboundConnectionFactory()
        .initiateConnectionWithListener(atSign, host, port);
    open.add(c);
    return c;
  }

  /// A connection to [atSign]'s atServer that has authenticated with pkam.
  Future<OutboundConnectionFactory> authenticated() async {
    final OutboundConnectionFactory c = await connect();
    // NOTE: `from:` must declare no client version, or the atServer writes an
    // error as JSON.
    final String challenge =
        (await c.sendRequestToServer('from:$atSign')).replaceAll('data:', '');
    final String digest = AuthenticationUtils.generatePKAMDigest(
        pkamPrivateKeyMap[atSign]!, challenge);
    expect(await c.sendRequestToServer('pkam:$digest'), 'data:success');
    return c;
  }

  /// [prefix] followed by the list of [commands], numbered from 1.
  String batchOf(String prefix, List<String> commands) => '$prefix${jsonEncode([
            for (final (int index, String command) in commands.indexed)
              {'id': index + 1, 'command': command}
          ])}';

  /// The entry [id] of an update that ran, which answers its commit id.
  Map<String, Object> updated(int id) => {
        'id': id,
        'response': {'data': matches(RegExp(r'^\d+$'))}
      };

  Future<void> expectAbsent(OutboundConnectionFactory c, String record) async {
    expect(await c.sendRequestToServer('llookup:$record'),
        startsWith('error:AT0015-'),
        reason: '$record does not exist');
  }

  Future<void> expectHolds(
      OutboundConnectionFactory c, String record, String value) async {
    expect(await c.sendRequestToServer('llookup:$record'), 'data:$value',
        reason: '$record holds $value');
  }

  test('With abortOnFailure, the commands after the first failure are skipped',
      () async {
    final OutboundConnectionFactory c = await authenticated();
    final String run = Uuid().v4();
    final String a = 'public:batch-a-$run$atSign';
    final String b = 'public:batch-b-$run$atSign';
    final String missing = 'public:batch-missing-$run$atSign';
    await expectAbsent(c, a);
    await expectAbsent(c, b);
    await expectAbsent(c, missing);

    final List<dynamic> entries = entriesOf(await c.sendRequestToServer(batchOf(
        'batch:abortOnFailure:',
        ['update:$a 1', 'llookup:$missing', 'update:$b 2'])));

    expect(entries, [
      updated(1),
      {
        'id': 2,
        'response': {'error_code': 'AT0015', 'error_message': 'key not found'}
      },
      {'id': 3, 'skipped': true}
    ]);
    await expectHolds(c, a, '1');
    await expectAbsent(c, b);
  });

  test('Without abortOnFailure, the commands after a failure still run',
      () async {
    final OutboundConnectionFactory c = await authenticated();
    final String run = Uuid().v4();
    final String a = 'public:batch-a-$run$atSign';
    final String b = 'public:batch-b-$run$atSign';
    final String missing = 'public:batch-missing-$run$atSign';
    await expectAbsent(c, a);
    await expectAbsent(c, b);
    await expectAbsent(c, missing);

    final List<dynamic> entries = entriesOf(await c.sendRequestToServer(
        batchOf('batch:', ['update:$a 1', 'llookup:$missing', 'update:$b 2'])));

    expect(entries, [
      updated(1),
      {
        'id': 2,
        'response': {'error_code': 'AT0015', 'error_message': 'key not found'}
      },
      updated(3)
    ]);
    await expectHolds(c, b, '2');
  });

  test('With abortOnFailure, a batch in which nothing fails runs every command',
      () async {
    final OutboundConnectionFactory c = await authenticated();
    final String run = Uuid().v4();
    final String a = 'public:batch-a-$run$atSign';
    final String b = 'public:batch-b-$run$atSign';
    await expectAbsent(c, a);
    await expectAbsent(c, b);

    final List<dynamic> entries = entriesOf(await c.sendRequestToServer(
        batchOf('batch:abortOnFailure:', ['update:$a 1', 'update:$b 2'])));

    expect(entries, [updated(1), updated(2)]);
    await expectHolds(c, a, '1');
    await expectHolds(c, b, '2');
  });

  test('A lock taken first is followed by the write it guards, in one request',
      () async {
    final OutboundConnectionFactory c = await authenticated();
    final String run = Uuid().v4();
    final String lock = 'batch-lock-$run$atSign';
    final String a = 'public:batch-a-$run$atSign';
    await expectAbsent(c, lock);
    await expectAbsent(c, a);

    final List<dynamic> entries = entriesOf(await c.sendRequestToServer(batchOf(
        'batch:abortOnFailure:',
        ['update:ttl:30000:immutable:true:$lock mine', 'update:$a 1'])));

    expect(entries, [updated(1), updated(2)]);
    await expectHolds(c, lock, 'mine');
    await expectHolds(c, a, '1');
  });

  test('A lock that is already held stops the write it guards', () async {
    final OutboundConnectionFactory c = await authenticated();
    final String run = Uuid().v4();
    final String lock = 'batch-lock-$run$atSign';
    final String a = 'public:batch-a-$run$atSign';
    expect(
        await c.sendRequestToServer(
            'update:ttl:30000:immutable:true:$lock theirs'),
        matches(RegExp(r'^data:\d+$')));
    await expectHolds(c, lock, 'theirs');
    await expectAbsent(c, a);

    final List<dynamic> entries = entriesOf(await c.sendRequestToServer(batchOf(
        'batch:abortOnFailure:',
        ['update:ttl:30000:immutable:true:$lock mine', 'update:$a 1'])));

    expect(entries, [
      {
        'id': 1,
        'response': {
          'error_code': 'AT0032',
          'error_message': 'Illegal state exception'
        }
      },
      {'id': 2, 'skipped': true}
    ]);
    await expectHolds(c, lock, 'theirs');
    await expectAbsent(c, a);
  });

  test(
      'With abortOnFailure, a batch carrying anything but the six is still'
      ' refused whole', () async {
    final OutboundConnectionFactory c = await authenticated();
    final String a = 'public:batch-a-${Uuid().v4()}$atSign';
    await expectAbsent(c, a);

    expect(
        await c.sendRequestToServer(
            batchOf('batch:abortOnFailure:', ['update:$a 1', 'monitor'])),
        'error:AT0003-Invalid syntax : a batch may carry only lookup, llookup,'
        ' plookup, notify, update and delete; entry 2 is not one');

    await expectAbsent(c, a);
  });

  group('Anything but abortOnFailure between batch: and the list is refused',
      () {
    for (final String row in [
      'stopOnFailure',
      'abortOnFailure:abortOnFailure',
    ]) {
      test(row, () async {
        final OutboundConnectionFactory c = await authenticated();
        final String a = 'public:batch-a-${Uuid().v4()}$atSign';
        await expectAbsent(c, a);

        expect(
            await c
                .sendRequestToServer(batchOf('batch:$row:', ['update:$a 1'])),
            startsWith('error:AT0003-Invalid syntax : Invalid syntax.'
                ' e.g batch:['));

        await expectAbsent(c, a);
      });
    }
  });

  test('The flag is read in any letter case', () async {
    final OutboundConnectionFactory c = await authenticated();
    final String run = Uuid().v4();
    final String a = 'public:batch-a-$run$atSign';
    final String missing = 'public:batch-missing-$run$atSign';
    await expectAbsent(c, a);
    await expectAbsent(c, missing);

    final List<dynamic> entries = entriesOf(await c.sendRequestToServer(
        batchOf('batch:ABORTONFAILURE:', ['llookup:$missing', 'update:$a 1'])));

    expect(entries, [
      {
        'id': 1,
        'response': {'error_code': 'AT0015', 'error_message': 'key not found'}
      },
      {'id': 2, 'skipped': true}
    ]);
    await expectAbsent(c, a);
  });

  test('An atServer that honours abortOnFailure says so in info', () async {
    final OutboundConnectionFactory c = await connect();

    final String answer = await c.sendRequestToServer('info');

    expect(answer, startsWith('data:{'));
    expect(
        jsonDecode(answer.substring('data:'.length))['features'],
        contains(allOf(containsPair('name', 'batch.abortOnFailure'),
            containsPair('status', 'GA'))));
  });
}
