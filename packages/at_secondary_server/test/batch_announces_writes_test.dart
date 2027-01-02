import 'dart:convert';

import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/verb/manager/verb_handler_manager.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'atsign_bound_harness.dart';
import 'test_utils.dart';

/// Catalogue: features/batch/batch_announces_writes.feature
void main() {
  /// Everything written to any connection, in the order it was written.
  final List<(InboundConnection, String)> wire = [];
  late _Monitor monitor;

  setUpAll(() async => await verbTestsSetUpAll());
  setUp(() async {
    wire.clear();
    await setUpAtSignBound();
    atServer.statsNotificationService.currentAtSign = alice;
    verbs = DefaultVerbHandlerManager(
      keyValueStore,
      outbound,
      cacheManager,
      atServer.statsNotificationService,
      notificationManager,
      enMgr,
      alice,
      commitLog: atCommitLog,
      accessLog: atAccessLog,
      secondaryAddressFinder: atDirectory,
    );
    monitor = _Monitor(wire)
      ..metadata.isAuthenticated = true
      ..metadata.authType = AuthType.apkam
      ..metadata.enrollmentId =
          await createAndPersistAnEnrollment('app', 'device', {'*': 'rw'});
    atServer.inboundConnectionManager.pool.add(monitor);
    await verbs.getVerbHandler('monitor')!.process('monitor', monitor);
    wire.clear();
  });
  tearDown(() async {
    atServer.statsNotificationService.currentAtSign = null;
    await verbTestsTearDown();
  });

  _Client client() => _Client(
      wire,
      InboundConnectionMetadata()
        ..isAuthenticated = true
        ..authType = AuthType.cram);

  /// The stats frames written to the monitor connection.
  List<Map<String, dynamic>> frames() => [
        for (final (InboundConnection to, String data) in wire)
          if (to == monitor && data.startsWith('notification: '))
            if (jsonDecode(data.substring('notification: '.length))
                case final Map<String, dynamic> frame
                when frame['key'] == 'statsNotification.$alice')
              frame
      ];

  /// Sends [commands] as one batch, [flag] before its list, and returns each
  /// entry's response.
  Future<List<dynamic>> batch(_Client from, List<String> commands,
      {String flag = ''}) async {
    await send(
        'batch:$flag${jsonEncode([
              for (final (int i, String command) in commands.indexed)
                {'id': i + 1, 'command': command}
            ])}',
        from);
    final String answer = from.writes.last;
    expect(answer, startsWith('data:['));
    return [
      for (final dynamic entry
          in jsonDecode(answer.substring('data:'.length, answer.indexOf('\n'))))
        entry['response']
    ];
  }

  test('A batch that writes is announced once', () async {
    final _Client writer = client();

    final List<dynamic> responses = await batch(writer, [
      'update:public:phone$alice 1',
      'update:public:email$alice 2',
      'delete:public:phone$alice',
    ]);

    expect(responses, everyElement(containsPair('data', isNotNull)));
    expect(frames(), hasLength(1));
    expect(frames().single['value'], responses.last['data']);
    expect(frames().single['value'],
        '${atCommitLog.lastCommittedSequenceNumber()}');
    expect(frames().single['operation'], 'delete');
    expect(
        [for (final (InboundConnection to, _) in wire) to], [writer, monitor],
        reason: 'the batch is answered, then the frame is written');
  });

  test(
      'A batch in which some writes fail is announced for those that succeeded',
      () async {
    final _Client writer = client();
    await send('update:immutable:true:public:fixed$alice 1', writer);
    wire.clear();

    final List<dynamic> responses = await batch(writer, [
      'update:public:phone$alice 1',
      'update:public:fixed$alice 2',
    ]);

    expect(responses.first, containsPair('data', isNotNull));
    expect(responses.last, contains('error_code'));
    expect(frames(), hasLength(1));
    expect(frames().single['value'], responses.first['data']);
    expect(frames().single['operation'], 'update');
  });

  test(
      'Given a batch of an update then a no-commit update, when it is answered,'
      ' then the frame carries the commit id of the first', () async {
    final List<dynamic> responses = await batch(client(), [
      'update:public:phone$alice 1',
      'update:nc:public:email$alice 2',
    ]);

    expect(responses.last, containsPair('data', '-1'));
    expect(frames(), hasLength(1));
    expect(frames().single['value'], responses.first['data']);
  });

  test(
      'Given a batch sent with abortOnFailure whose second write fails, when it'
      ' is answered, then one frame carries the commit id of the first',
      () async {
    final _Client writer = client();
    await send('update:immutable:true:public:fixed$alice 1', writer);
    wire.clear();

    final List<dynamic> responses = await batch(
        writer,
        [
          'update:public:phone$alice 1',
          'update:public:fixed$alice 2',
          'update:public:email$alice 3',
        ],
        flag: 'abortOnFailure:');

    expect(responses[1], contains('error_code'));
    expect(responses[2], isNull, reason: 'the third write is skipped');
    expect(frames(), hasLength(1));
    expect(frames().single['value'], responses.first['data']);
    expect(frames().single['value'],
        '${atCommitLog.lastCommittedSequenceNumber()}');
  });

  test('A batch that writes nothing is not announced', () async {
    final _Client writer = client();
    await send('update:immutable:true:public:fixed$alice 1', writer);
    wire.clear();

    final List<dynamic> lookups = await batch(writer, [
      'llookup:public:fixed$alice',
      'llookup:public:fixed$alice',
    ]);
    final List<dynamic> failures = await batch(writer, [
      'update:public:fixed$alice 2',
      'delete:public:fixed$alice',
    ]);

    expect(lookups, everyElement(containsPair('data', '1')));
    expect(failures, everyElement(contains('error_code')));
    expect(frames(), isEmpty);
  });

  test('A refused write is not announced', () async {
    final String enrollmentId = Uuid().v4();
    await keyValueStore.put(
        enMgr.buildEnrollmentKey(enrollmentId),
        AtData()
          ..data = jsonEncode({
            'sessionId': '123',
            'appName': 'wavi',
            'deviceName': 'pixel',
            'namespaces': {'*': 'rw'},
            'apkamPublicKey': 'testPublicKeyValue',
            'requestType': 'newEnrollment',
            'approval': {'state': 'revoked'}
          }));
    final _Client revoked = _Client(
        wire,
        InboundConnectionMetadata()
          ..isAuthenticated = true
          ..authType = AuthType.apkam
          ..enrollmentId = enrollmentId);
    // NOTE an accepted update first, so the update handler has answered one.
    await send('update:public:phone$alice 1', client());
    expect(frames(), hasLength(1));
    wire.clear();

    await send('update:public:phone$alice 2', revoked);

    expect(revoked.writes.single, startsWith('error:AT0027'));
    expect(revoked.closeCount, 1);
    expect(frames(), isEmpty);
  });
}

/// A client's connection which also records its writes on [wire].
class _Client extends Connection {
  _Client(this.wire, super.metadata);

  final List<(InboundConnection, String)> wire;

  @override
  Future<void> write(String data) async {
    wire.add((this, data));
    await super.write(data);
  }
}

/// A connection for a monitor feed, which records its writes on [wire].
class _Monitor extends DummyInboundConnection {
  _Monitor(this.wire);

  final List<(InboundConnection, String)> wire;

  @override
  Future<void> write(String data) async {
    wire.add((this, data));
  }
}
