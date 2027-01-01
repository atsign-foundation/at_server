import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/enroll/enroll_datastore_value.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/verb/executor/default_verb_executor.dart';
import 'package:at_secondary/src/verb/manager/verb_handler_manager.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

/// Catalogue: features/scan/scan_another_atsign.feature
void main() {
  late DefaultVerbHandlerManager handlers;

  setUp(() async {
    await verbTestsSetUp();
    handlers = DefaultVerbHandlerManager(
      keyValueStore,
      mockOutboundClientManager,
      cacheManager,
      statsNotificationService,
      notificationManager,
      enMgr,
      alice,
      commitLog: atCommitLog,
      accessLog: atAccessLog,
      secondaryAddressFinder: mockSecondaryAddressFinder,
    );
  });

  tearDown(verbTestsTearDown);

  FakeInboundConnection connection(AuthType authType, {String? enrollmentId}) =>
      FakeInboundConnection(
          FakeSocket(),
          InboundConnectionMetadata()
            ..isAuthenticated = true
            ..authType = authType
            ..enrollmentId = enrollmentId);

  FakeInboundConnection cram() => connection(AuthType.cram);

  Future<FakeInboundConnection> enrolled(Map<String, String> grants) async =>
      connection(AuthType.apkam,
          enrollmentId:
              await createAndPersistAnEnrollment('app', 'device', grants));

  /// What [client] is answered when it sends [command], without the prompt.
  Future<String> send(FakeInboundConnection client, String command) async {
    final int before = client.writes.length;
    try {
      await DefaultVerbExecutor().execute(command, client, handlers);
    } catch (e, st) {
      await GlobalExceptionHandler.getInstance()
          .handleThrown(e, stackTrace: st, atConnection: client);
    }
    return client.writes.sublist(before).join().split('\n').first;
  }

  /// Has @bob's atServer answer [request] with [answer].
  void bobAnswers(String answer, {String request = 'scan'}) {
    when(() => mockOutboundConnection.write('$request\n')).thenAnswer(
        (_) async => socketOnDataFn(utf8.encode('$answer\n$alice@')));
  }

  const List<String> shared = [
    'plan.wavi@bob',
    'msg.chat.wavi@bob',
    'plan.buzz@bob',
    'phone@bob',
    'shared_key@bob',
  ];

  group('A client is listed the names it may look up', () {
    const List<String> inWavi = [
      'plan.wavi@bob',
      'msg.chat.wavi@bob',
      'shared_key@bob',
    ];
    for (final (String holding, Map<String, String>? grants, List<String> names)
        in [
      ('wavi, rw', {'wavi': 'rw'}, inWavi),
      ('wavi, r', {'wavi': 'r'}, inWavi),
      (
        'chat.wavi, rw',
        {'chat.wavi': 'rw'},
        ['msg.chat.wavi@bob', 'shared_key@bob']
      ),
      ('*, rw', {'*': 'rw'}, shared),
      ('a CRAM connection', null, shared),
    ]) {
      test(holding, () async {
        final client = grants == null ? cram() : await enrolled(grants);
        bobAnswers('data:${jsonEncode(shared)}');

        expect(await send(client, 'scan:@bob'), 'data:${jsonEncode(names)}');
      });
    }
  });

  test('A scan that finds no name the client may look up answers an empty list',
      () async {
    final client = await enrolled({'wavi': 'rw'});
    bobAnswers('data:["plan.buzz@bob"]');

    expect(await send(client, 'scan:@bob'), 'data:[]');
  });

  test("A pattern is passed on to the other atSign's atServer as it is",
      () async {
    final client = await enrolled({'wavi': 'rw'});
    bobAnswers('data:["plan.wavi@bob"]', request: 'scan ^plan.*');

    expect(await send(client, 'scan:@bob ^plan.*'), 'data:["plan.wavi@bob"]');
    verify(() => mockOutboundConnection.write('scan ^plan.*\n')).called(1);
  });

  group('An answer that is not a list of names is an error to the client', () {
    for (final (String holding, String answer) in [
      ('wavi', 'hello'),
      ('wavi', '{"a":1}'),
      ('wavi', 'null'),
      ('wavi', '["plan.wavi@bob",1]'),
      ('a CRAM connection', 'hello'),
      ('a CRAM connection', '{"a":1}'),
      ('a CRAM connection', '["plan.wavi@bob",1]'),
    ]) {
      test('$holding, $answer', () async {
        final client =
            holding == 'wavi' ? await enrolled({'wavi': 'rw'}) : cram();
        bobAnswers('data:$answer');

        expect(
            await send(client, 'scan:@bob'),
            'error:AT0011-Internal server exception : '
            "@bob's atServer answered a scan with something other than a list"
            ' of names');
        expect(client.closeCount, 0, reason: 'the connection stays open');
      });
    }
  });

  test(
      'an enrollment revoked while the other atSign is asked is listed nothing',
      () async {
    final client = await enrolled({'wavi': 'rw'});
    final String id = client.metadata.enrollmentId!;
    when(() => mockOutboundConnection.write('scan\n')).thenAnswer((_) async {
      final record = EnrollDataStoreValue.fromJson(
          jsonDecode(jsonEncode(await enMgr.getEnrollmentById(id))))
        ..approval = EnrollApproval(EnrollmentStatus.revoked.name);
      await enMgr.put(
          id, AtData()..data = jsonEncode(record), EnrollmentStatus.revoked);
      socketOnDataFn(utf8.encode('data:["plan.wavi@bob"]\n$alice@'));
    });

    expect(await send(client, 'scan:@bob'), 'data:[]');
  });

  group('the names listed are exactly those whose lookup is authorised', () {
    final Map<String, Future<FakeInboundConnection> Function()> clients = {
      'CRAM': () async => cram(),
      '*, rw': () => enrolled({'*': 'rw'}),
      '*, r': () => enrolled({'*': 'r'}),
      '*, rw and __manage, rw': () => enrolled({'*': 'rw', '__manage': 'rw'}),
      '__manage, rw': () => enrolled({'__manage': 'rw'}),
      'wavi, rw': () => enrolled({'wavi': 'rw'}),
      'wavi, r': () => enrolled({'wavi': 'r'}),
      'chat.wavi, rw': () => enrolled({'chat.wavi': 'rw'}),
      'wavi, rw and buzz, r': () => enrolled({'wavi': 'rw', 'buzz': 'r'}),
      'no enrollment id': () async => connection(AuthType.apkam),
    };

    for (final MapEntry(key: String holding, value: login) in clients.entries) {
      test(holding, () async {
        final client = await login();
        final String ownId = client.metadata.enrollmentId ?? 'none';
        final List<String> names = [
          ...shared,
          'Plan.WAVI@bob',
          '_hidden.wavi@bob',
          '_hidden@bob',
          'plan.notwavi@bob',
          'plan.wavi.buzz@bob',
          'plan.chat@bob',
          'wavi@bob',
          '🛠️.wavi@bob',
          'k1.__ck.wavi@bob',
          'k2.__ck.buzz@bob',
          'config.__atserver@bob',
          'x.__global@bob',
          'x.__manage@bob',
          '$ownId.new.enrollments.__manage@bob',
          'x.$ownId.a.__e@bob',
          'x.someone.a.__e@bob',
          'x.wavi.someone.a.__e@bob',
          'publickey@bob',
          'signing_publickey@bob',
          'signing_privatekey@bob',
          'shared_key.carol@bob',
          'plan.wavi@carol',
          'plan.buzz@alice',
        ];
        for (final String name in names) {
          bobAnswers('data:{"key":"k","data":"v","metaData":{}}',
              request: 'lookup:all:$name');
        }
        bobAnswers('data:${jsonEncode(names)}');

        final List<String> authorised = [];
        for (final String name in names) {
          final String answer = await send(client, 'lookup:$name');
          expect(answer, isNot(contains('AT0003')),
              reason: '$name must reach the authorisation check');
          if (!answer.contains('is not authorized to lookup key')) {
            authorised.add(name);
          }
        }

        expect(decodeResponseAsList('${await send(client, 'scan:@bob')}\n'),
            authorised);
      });
    }
  });
}
