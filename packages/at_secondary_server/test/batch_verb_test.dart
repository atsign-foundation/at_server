import 'dart:convert';

import 'package:at_commons/at_commons.dart'
    show EnrollmentStatus, InfoFeatures, Response;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart'
    show AtData;
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/enroll/enrollment_manager.dart';
import 'package:at_secondary/src/verb/handler/batch_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'test_utils.dart';

/// Catalogue: features/batch/batch_verbs.feature
/// Catalogue: features/batch/batch_abort_on_failure.feature
void main() {
  setUpAll(() async => await verbTestsSetUpAll());
  setUp(() async {
    await setUpAtSignBound();
    await enMgr.serialiseMutation(() => enMgr.mintPrimary('a pkam key'));
  });
  tearDown(() async => await verbTestsTearDown());

  /// @alice's client, authenticated with [auth]; a pkam stands on the
  /// primary enrollment, as a legacy pkam does.
  Connection client(AuthType auth) => Connection(InboundConnectionMetadata()
    ..isAuthenticated = true
    ..authType = auth
    ..enrollmentId =
        auth == AuthType.cram ? null : EnrollmentManager.primaryEnrollmentId);

  String batchOf(List<Object?> entries) => 'batch:${jsonEncode(entries)}';

  /// The entries of the batch answer last written to [connection].
  List<dynamic> entriesOf(Connection connection) {
    final String answer = connection.writes.last;
    expect(answer, startsWith('data:['));
    return jsonDecode(answer.substring('data:'.length).split('\n').first);
  }

  group('A batch carrying anything but the six is refused whole', () {
    // Ids differ from positions, so the refusal must name the position (2),
    // not the refused entry's id (9).
    final Object update = {'id': 7, 'command': 'update:public:phone$alice 1'};
    for (final (AuthType auth, String row, List<Object?> entries) in [
      (
        AuthType.pkamLegacy,
        'monitor',
        [
          {'id': 9, 'command': 'monitor'}
        ]
      ),
      (
        AuthType.pkamLegacy,
        'cram:<digest>',
        [
          {'id': 9, 'command': 'cram:abc'}
        ]
      ),
      (
        AuthType.cram,
        'pkam:<digest>',
        [
          {'id': 9, 'command': 'pkam:abc'}
        ]
      ),
      (
        AuthType.pkamLegacy,
        'from:@alice',
        [
          {'id': 9, 'command': 'from:$alice'}
        ]
      ),
      (
        AuthType.pkamLegacy,
        'notify:list',
        [
          {'id': 9, 'command': 'notify:list'}
        ]
      ),
      (
        AuthType.pkamLegacy,
        'notify:remove, with no id',
        [
          {'id': 9, 'command': 'notify:remove'},
          {'id': 9, 'command': 'notify:removeX'}
        ]
      ),
      (
        AuthType.pkamLegacy,
        'notify:all:@bob:phone.wavi@alice:v',
        [
          {'id': 9, 'command': 'notify:all:@bob:phone.wavi$alice:v'}
        ]
      ),
      (
        AuthType.pkamLegacy,
        'batch:[{"id":1,"command":"noop:0"}]',
        [
          {'id': 9, 'command': 'batch:[{"id":1,"command":"noop:0"}]'}
        ]
      ),
      (
        AuthType.pkamLegacy,
        'stream:init@carol namespace:wavi s1 f.txt 12',
        [
          {'id': 9, 'command': 'stream:init@carol namespace:wavi s1 f.txt 12'}
        ]
      ),
      (
        AuthType.pkamLegacy,
        '{"id":9}, an entry with no command',
        [
          {'id': 9},
          {'id': 9, 'command': 7},
          {'id': 9, 'commmand': 'update:public:phone$alice 2'},
          {'id': '9', 'command': 'update:public:phone$alice 2'},
          5,
          'update:public:phone$alice 2',
          null,
          [
            {'id': 9},
            {'id': 3, 'command': 'monitor'}
          ],
        ]
      ),
    ]) {
      test('${auth == AuthType.cram ? 'cram' : 'pkam'}, $row', () async {
        for (final Object? entry in entries) {
          final List<Object?> after = entry is List ? entry : [entry];
          final Connection connection = client(auth);
          final List<Object?> before = await footprint();

          await send(batchOf([update, ...after]), connection);

          expect(
              connection.writes,
              [
                'error:AT0003-Invalid syntax : a batch may carry only lookup,'
                    ' llookup, plookup, notify, update and delete; entry 2 is'
                    ' not one\n$alice@'
              ],
              reason: 'entries after the first: ${jsonEncode(after)}');
          expect(await footprint(), before,
              reason: 'public:phone$alice still does not exist');
          expect(connection.closeCount, 0);
          expect(connection.metadata.isAuthenticated, isTrue);
          expect(connection.metadata.authType, auth);
        }
      });
    }

    test('the refusal names the entry by its position, not its id', () async {
      final Connection connection = client(AuthType.pkamLegacy);
      final List<Object?> before = await footprint();

      await send(
          batchOf([
            {'id': 7, 'command': 'update:public:phone$alice 1'},
            {'id': 9, 'command': 'llookup:public:phone$alice'},
            {'id': 1, 'command': 'monitor'},
          ]),
          connection);

      expect(connection.writes, [
        'error:AT0003-Invalid syntax : a batch may carry only lookup,'
            ' llookup, plookup, notify, update and delete; entry 3 is'
            ' not one\n$alice@'
      ]);
      expect(await footprint(), before);
    });

    test('when a batch is not valid JSON, then it is refused with AT0003',
        () async {
      final Connection connection = client(AuthType.cram);

      await send('batch:[{"id":1,"command":"update:public:phone$alice 1"}',
          connection);

      expect(connection.writes.single, startsWith('error:AT0003'));
      expect(await keyValueStore.exists('public:phone$alice'), isFalse);
    });
  });

  /// The response a batch entry carries for a command that answered
  /// [answer] on its own.
  Map<String, Object?> asEntry(String answer) {
    final String line = answer.split('\n').first;
    if (line.startsWith('data:')) {
      return {'data': line.substring('data:'.length)};
    }
    final RegExpMatch? error =
        RegExp(r'^error:(AT\d{4})-(.*?)(?: : .*)?$').firstMatch(line);
    expect(error, isNotNull, reason: 'an answer of a known form: $line');
    return {'error_code': error!.group(1), 'error_message': error.group(2)};
  }

  group('A batch carrying one of the six runs it', () {
    for (final (String command, bool reads) in [
      ('lookup:phone$alice', true),
      ('llookup:public:phone$alice', true),
      ('plookup:phone$alice', true),
      ('notify:update:$alice:phone.wavi$alice:v', false),
      ('update:public:phone$alice 2', false),
      ('update:meta:public:phone$alice:ttr:-1', false),
      ('delete:public:phone$alice', false),
    ]) {
      test(command, () async {
        final Connection connection = client(AuthType.pkamLegacy);
        await send('update:public:phone$alice 1', connection);
        String? alone;
        if (reads) {
          await send(command, connection);
          alone = connection.writes.last;
        }

        await send(
            batchOf([
              {'id': 1, 'command': command}
            ]),
            connection);

        final List<dynamic> entries = entriesOf(connection);
        expect(entries, hasLength(1));
        expect(entries.single['id'], 1);
        if (alone != null) {
          expect(entries.single['response'], asEntry(alone),
              reason: 'what $command answers on its own: $alone');
        } else {
          expect(entries.single['response'], containsPair('data', isNotNull));
          expect(entries.single['response'], isNot(contains('error_code')));
        }
      });
    }
  });

  test('A batch runs its commands in order', () async {
    final Connection connection = client(AuthType.pkamLegacy);

    await send(
        batchOf([
          {'id': 1, 'command': 'update:public:phone$alice 1'},
          {'id': 2, 'command': 'llookup:public:phone$alice'},
          {'id': 3, 'command': 'delete:public:phone$alice'},
          {'id': 4, 'command': 'llookup:public:phone$alice'},
        ]),
        connection);

    final List<dynamic> entries = entriesOf(connection);
    expect(entries.map((dynamic e) => e['id']), [1, 2, 3, 4]);
    expect(entries[1]['response']['data'], '1');
    expect(entries[3]['response']['error_code'], 'AT0015');
  });

  test(
      'A command in a batch that throws an Error is answered AT0010, and the'
      ' others still run', () async {
    final Connection connection = client(AuthType.pkamLegacy);
    const String throwing = 'update:public:throws@alice 1';
    final BatchVerbHandler batch =
        BatchVerbHandler(keyValueStore, _Throwing(verbs, throwing));

    await batch.process(
        batchOf([
          {'id': 1, 'command': throwing},
          {'id': 2, 'command': 'update:public:phone$alice 1'},
        ]),
        connection);

    final List<dynamic> entries = entriesOf(connection);
    expect(entries[0], {
      'id': 1,
      'response': {
        'error_code': 'AT0010',
        'error_message': 'Internal server error'
      }
    });
    expect(entries[1]['response']['data'], isNotNull);
    expect((await keyValueStore.get('public:phone$alice'))?.data, '1');
  });

  test(
      'A command in a batch that throws an Exception with no error code is'
      ' answered AT0011, and the others still run', () async {
    final Connection connection = client(AuthType.pkamLegacy);
    const String throwing = 'update:public:throws@alice 1';
    final BatchVerbHandler batch = BatchVerbHandler(keyValueStore,
        _Throwing(verbs, throwing, () => Exception('a handler that throws')));

    await batch.process(
        batchOf([
          {'id': 1, 'command': throwing},
          {'id': 2, 'command': 'update:public:phone$alice 1'},
        ]),
        connection);

    final List<dynamic> entries = entriesOf(connection);
    expect(entries, hasLength(2));
    expect(entries[0], {
      'id': 1,
      'response': {
        'error_code': 'AT0011',
        'error_message': 'Internal server exception'
      }
    });
    expect(entries[1]['id'], 2);
    expect(entries[1]['response']['data'], isNotNull);
    expect((await keyValueStore.get('public:phone$alice'))?.data, '1');
  });

  test(
      'A malformed notify in a batch that only begins like notify:all is'
      ' answered AT0003, and the others still run', () async {
    final Connection connection = client(AuthType.pkamLegacy);

    await send(
        batchOf([
          {'id': 1, 'command': 'notify:allergies.wavi$alice:v'},
          {'id': 2, 'command': 'update:public:phone$alice 1'},
        ]),
        connection);

    final List<dynamic> entries = entriesOf(connection);
    expect(entries, hasLength(2));
    expect(entries[0], {
      'id': 1,
      'response': {'error_code': 'AT0003', 'error_message': 'Invalid syntax'}
    });
    expect(entries[1]['id'], 2);
    expect(entries[1]['response']['data'], isNotNull);
    expect((await keyValueStore.get('public:phone$alice'))?.data, '1');
  });

  test('when a batch is not a list, then it is refused with AT0003', () async {
    final Connection connection = client(AuthType.cram);

    await send(
        'batch:{"id":1,"command":"update:public:phone$alice 1"}', connection);

    expect(connection.writes, [
      'error:AT0003-Invalid syntax : a batch is a list of entries\n$alice@'
    ]);
    expect(await keyValueStore.exists('public:phone$alice'), isFalse);
  });

  group('Given a batch sent with abortOnFailure', () {
    /// A `batch:abortOnFailure:` of [commands], with ids counting from 1.
    String abortingBatchOf(List<String> commands) =>
        'batch:abortOnFailure:${jsonEncode([
              for (final (int index, String command) in commands.indexed)
                {'id': index + 1, 'command': command}
            ])}';

    test(
        'when a command throws an Error, then it is answered AT0010 and the'
        ' rest are skipped', () async {
      final Connection connection = client(AuthType.pkamLegacy);
      const String throwing = 'update:public:throws@alice 1';
      final BatchVerbHandler batch =
          BatchVerbHandler(keyValueStore, _Throwing(verbs, throwing));

      await batch.process(
          abortingBatchOf([
            throwing,
            'update:public:phone$alice 1',
            'llookup:public:phone$alice',
          ]),
          connection);

      expect(entriesOf(connection), [
        {
          'id': 1,
          'response': {
            'error_code': 'AT0010',
            'error_message': 'Internal server error'
          }
        },
        {'id': 2, 'skipped': true},
        {'id': 3, 'skipped': true},
      ]);
      expect(await keyValueStore.exists('public:phone$alice'), isFalse);
    });

    test(
        'when a command throws an Exception with no error code, then it is'
        ' answered AT0011 and the rest are skipped', () async {
      final Connection connection = client(AuthType.pkamLegacy);
      const String throwing = 'update:public:throws@alice 1';
      final BatchVerbHandler batch = BatchVerbHandler(keyValueStore,
          _Throwing(verbs, throwing, () => Exception('a handler that throws')));

      await batch.process(
          abortingBatchOf([
            throwing,
            'update:public:phone$alice 1',
            'llookup:public:phone$alice',
          ]),
          connection);

      expect(entriesOf(connection), [
        {
          'id': 1,
          'response': {
            'error_code': 'AT0011',
            'error_message': 'Internal server exception'
          }
        },
        {'id': 2, 'skipped': true},
        {'id': 3, 'skipped': true},
      ]);
      expect(await keyValueStore.exists('public:phone$alice'), isFalse);
    });

    test('when the last command fails, then no entry is skipped', () async {
      final Connection connection = client(AuthType.pkamLegacy);

      await send(
          abortingBatchOf([
            'update:public:phone$alice 1',
            'update:public:other$alice 2',
            'llookup:public:missing$alice',
          ]),
          connection);

      final List<dynamic> entries = entriesOf(connection);
      expect(entries.map((dynamic e) => (e as Map).keys), [
        ['id', 'response'],
        ['id', 'response'],
        ['id', 'response'],
      ]);
      expect(entries[2]['response']['error_code'], 'AT0015');
      expect((await keyValueStore.get('public:other$alice'))?.data, '2');
    });

    test(
        'when the connection\'s enrollment is no longer approved by the time a'
        ' command runs, then that command carries the enrollment\'s error and'
        ' the rest are skipped', () async {
      final Connection connection = client(AuthType.pkamLegacy);
      const String revokedAfter = 'update:public:first@alice 1';
      final BatchVerbHandler batch =
          BatchVerbHandler(keyValueStore, _Revoking(verbs, revokedAfter));

      await batch.process(
          abortingBatchOf([
            revokedAfter,
            'update:public:phone$alice 1',
            'update:public:other$alice 2',
          ]),
          connection);

      final List<dynamic> entries = entriesOf(connection);
      expect(entries[0]['response']['data'], isNotNull);
      expect(entries.sublist(1), [
        {
          'id': 2,
          'response': {
            'error_code': 'AT0027',
            'error_message':
                'The enrollment id: primary is revoked. Closing the connection'
          }
        },
        {'id': 3, 'skipped': true},
      ]);
      expect(await keyValueStore.exists('public:phone$alice'), isFalse);
      // NOTE each command that runs on a revoked enrollment closes the
      // connection, so one close means one such command ran.
      expect(connection.closeCount, 1);
    });

    test('when a lookup is answered with no data, then the batch goes on',
        () async {
      final Connection connection = client(AuthType.pkamLegacy);
      await send('update:ttb:60000:public:unborn$alice v', connection);
      await send('update:ttl:1:public:expired$alice v', connection);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final DateTime now = DateTime.now().toUtc();
      final AtData? unborn = await keyValueStore.get('public:unborn$alice');
      expect(unborn?.metaData?.availableAt?.isAfter(now), isTrue,
          reason: 'public:unborn$alice is stored, its ttb still to pass');
      final AtData? expired = await keyValueStore.get('public:expired$alice');
      expect(expired?.metaData?.expiresAt?.isBefore(now), isTrue,
          reason: 'public:expired$alice is stored, its ttl passed');

      for (final (String looked, String written) in [
        ('public:unborn$alice', 'public:after.unborn$alice'),
        ('public:expired$alice', 'public:after.expired$alice'),
      ]) {
        await send(
            'batch:abortOnFailure:[{"id":1,"command":"llookup:$looked"},'
            '{"id":2,"command":"update:$written 1"}]',
            connection);

        expect(
            entriesOf(connection),
            [
              {'id': 1, 'response': {}},
              {
                'id': 2,
                'response': {'data': isNotNull}
              },
            ],
            reason: 'llookup:$looked answers neither data nor an error, and the'
                ' update after it runs');
        expect((await keyValueStore.get(written))?.data, '1');
      }
    });

    test('when a delete names a key with no record, then the batch goes on',
        () async {
      final Connection connection = client(AuthType.pkamLegacy);
      expect(await keyValueStore.exists('public:missing$alice'), isFalse);

      await send(
          abortingBatchOf([
            'delete:public:missing$alice',
            'update:public:phone$alice 1',
          ]),
          connection);

      expect(entriesOf(connection), [
        {
          'id': 1,
          'response': {'data': isNotNull}
        },
        {
          'id': 2,
          'response': {'data': isNotNull}
        },
      ]);
      expect((await keyValueStore.get('public:phone$alice'))?.data, '1');
    });

    test('when the flag is in another letter case, then the rest are skipped',
        () async {
      final Connection connection = client(AuthType.pkamLegacy);

      await send(
          'batch:ABORTONFAILURE:'
          '[{"id":1,"command":"llookup:public:missing$alice"},'
          '{"id":2,"command":"update:public:phone$alice 1"}]',
          connection);

      expect(entriesOf(connection), [
        {
          'id': 1,
          'response': {'error_code': 'AT0015', 'error_message': 'key not found'}
        },
        {'id': 2, 'skipped': true},
      ]);
      expect(await keyValueStore.exists('public:phone$alice'), isFalse);
    });
  });

  group('Given a batch that is not a list', () {
    test(
        'when nothing follows batch:, then it is refused with a batch is a list'
        ' of entries', () async {
      final Connection connection = client(AuthType.cram);

      await send('batch:', connection);

      expect(connection.writes, [
        'error:AT0003-Invalid syntax : a batch is a list of entries\n$alice@'
      ]);
    });

    test(
        'when another word stands where the flag would, then it is refused with'
        ' a batch is a list of entries', () async {
      final Connection connection = client(AuthType.cram);

      await send(
          'batch:stopOnFailure:'
          '[{"id":1,"command":"update:public:phone$alice 1"}]',
          connection);

      expect(connection.writes, [
        'error:AT0003-Invalid syntax : a batch is a list of entries\n$alice@'
      ]);
      expect(await keyValueStore.exists('public:phone$alice'), isFalse);
    });
  });

  group('Given a very long batch', () {
    test('when it is 5 million characters long, then its commands are answered',
        () async {
      final Connection connection = client(AuthType.pkamLegacy);
      final String value = 'v' * 2500000;
      final String command = batchOf([
        {'id': 1, 'command': 'update:public:phone$alice $value'},
        {'id': 2, 'command': 'update:public:other$alice $value'},
      ]);
      expect(command.length, greaterThan(5000000));

      await send(command, connection);

      final List<dynamic> entries = entriesOf(connection);
      expect(entries.map((dynamic e) => e['id']), [1, 2]);
      for (final dynamic entry in entries) {
        expect(entry['response'], containsPair('data', isNotNull));
        expect(entry['response'], isNot(contains('error_code')));
      }
      expect((await keyValueStore.get('public:other$alice'))?.data?.length,
          2500000);
    });
  });

  group('Given info', () {
    test('when it lists its features, then batch.abortOnFailure is GA',
        () async {
      final Connection connection = client(AuthType.cram);

      await send('info', connection);

      final InfoFeatures features =
          InfoFeatures.parse(connection.writes.single.split('\n').first)!;
      expect(features.statusOf('batch.abortOnFailure'), 'GA');
    });
  });
}

/// The atServer's verb handlers, but with [_command] run by a handler that
/// throws what [_thrown] makes: a [StateError] unless told otherwise.
class _Throwing implements VerbHandlerManager {
  _Throwing(this._verbs, this._command, [Object Function()? thrown])
      : _thrown = thrown ?? (() => StateError('a handler that throws'));

  final VerbHandlerManager _verbs;
  final String _command;
  final Object Function() _thrown;

  @override
  VerbHandler? getVerbHandler(String command) => command == _command
      ? _ThrowingUpdate(_thrown)
      : _verbs.getVerbHandler(command);
}

class _ThrowingUpdate extends UpdateVerbHandler {
  _ThrowingUpdate(this._thrown)
      : super(keyValueStore, statsNotificationService, notificationManager,
            alice);

  final Object Function() _thrown;

  @override
  Future<Response> processInternal(
          String command, InboundConnection atConnection) async =>
      throw _thrown();
}

/// The atServer's verb handlers, but with [_command] run by an update handler
/// that revokes the primary enrollment once the command has run.
class _Revoking implements VerbHandlerManager {
  _Revoking(this._verbs, this._command);

  final VerbHandlerManager _verbs;
  final String _command;

  @override
  VerbHandler? getVerbHandler(String command) =>
      command == _command ? _RevokingUpdate() : _verbs.getVerbHandler(command);
}

class _RevokingUpdate extends UpdateVerbHandler {
  _RevokingUpdate()
      : super(keyValueStore, statsNotificationService, notificationManager,
            alice);

  @override
  Future<Response> processInternal(
      String command, InboundConnection atConnection) async {
    final Response response =
        await super.processInternal(command, atConnection);
    const String id = EnrollmentManager.primaryEnrollmentId;
    final enrollment = await enMgr.getEnrollmentById(id);
    enrollment.approval!.state = EnrollmentStatus.revoked.name;
    await enMgr.put(id, AtData()..data = jsonEncode(enrollment.toJson()),
        EnrollmentStatus.revoked);
    return response;
  }
}
