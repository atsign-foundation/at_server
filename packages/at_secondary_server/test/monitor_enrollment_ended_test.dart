import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/verb/handler/monitor_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:test/test.dart';

import 'test_utils.dart';

/// Catalogue: features/enrollment/monitor_enrollment_ended.feature
void main() {
  late MonitorVerbHandler monitor;

  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp();
    monitor = MonitorVerbHandler(keyValueStore, notificationManager);
    atServer.statsNotificationService.currentAtSign = alice;
  });

  tearDown(() async => await verbTestsTearDown());

  Future<void> runMonitor(_Connection connection) async {
    atServer.inboundConnectionManager.pool.add(connection);
    await monitor.processVerb(Response(), monitor.parse('monitor'), connection);
    expect(connection.writes, isEmpty, reason: 'precondition');
  }

  Future<String> enrollment(String device) =>
      createAndPersistAnEnrollment('chat', device, {'wavi': 'rw'});

  _Connection apkamConnection(String enrollmentId) => _Connection()
    ..metadata.isAuthenticated = true
    ..metadata.authType = AuthType.apkam
    ..metadata.enrollmentId = enrollmentId
    ..metadata.sessionID = 'apkam-session-$enrollmentId';

  Future<void> expire(String enrollmentId) async {
    final AtData record = (await keyValueStore
        .get(enMgr.buildEnrollmentKey(enrollmentId)))!;
    record.metaData = AtMetaData()
      ..expiresAt = DateTime.now().subtract(const Duration(seconds: 1));
    await enMgr.put(enrollmentId, record, EnrollmentStatus.approved);
  }

  Future<void> notify(String id) async {
    notificationManager.enqueue((AtNotificationBuilder()
          ..id = id
          ..fromAtSign = bob
          ..toAtSign = alice
          ..notification = '$alice:phone.wavi$bob'
          ..notificationDateTime = DateTime.now()
          ..type = NotificationType.received)
        .build());
    await notificationManager.monitorsIdle;
  }

  Future<void> stats() => atServer.statsNotificationService
      .writeStatsToMonitor(latestCommitID: '7', operationType: 'update');

  Matcher notification(String id) =>
      allOf(startsWith('notification: '), contains('"id":"$id"'));

  final Matcher statsFrame = contains('statsNotification.$alice');

  test('Stats frame after expiry', () async {
    final String e1 = await enrollment('phone');
    final _Connection connection = apkamConnection(e1);
    await runMonitor(connection);
    await expire(e1);

    await stats();

    expect(connection.writes, isEmpty);
    expect(connection.closeCount, 1);
  });

  test('Notification after expiry', () async {
    final String e1 = await enrollment('phone');
    final _Connection connection = apkamConnection(e1);
    await runMonitor(connection);
    await expire(e1);
    // The expired-keys pass has removed the record by the time of the push.
    await keyValueStore.deleteExpiredKeys();
    expect(await keyValueStore.exists(enMgr.buildEnrollmentKey(e1)), isFalse,
        reason: 'precondition');

    await notify('n1');

    expect(connection.writes, isEmpty);
    expect(connection.closeCount, 1);
  });

  test('Still approved', () async {
    final _Connection connection = apkamConnection(await enrollment('phone'));
    await runMonitor(connection);

    await notify('n1');
    await stats();

    expect(connection.writes, [notification('n1'), statsFrame]);
    expect(connection.closeCount, 0);
  });

  test('Other connections', () async {
    final String e1 = await enrollment('phone');
    final _Connection ended = apkamConnection(e1);
    final _Connection live = apkamConnection(await enrollment('tablet'));
    await runMonitor(ended);
    await runMonitor(live);
    await expire(e1);

    await stats();

    expect(ended.writes, isEmpty);
    expect(ended.closeCount, 1);
    expect(live.writes, [statsFrame]);
    expect(live.closeCount, 0);
  });

  test('A revoked enrollment closes its monitor as an expired one does',
      () async {
    final String e1 = await enrollment('phone');
    final _Connection connection = apkamConnection(e1);
    await runMonitor(connection);
    final AtData record =
        (await keyValueStore.get(enMgr.buildEnrollmentKey(e1)))!;
    record.data = jsonEncode(jsonDecode(record.data!)
      ..['approval'] = {'state': EnrollmentStatus.revoked.name});
    await enMgr.put(e1, record, EnrollmentStatus.revoked);

    await stats();

    expect(connection.writes, isEmpty);
    expect(connection.closeCount, 1);
  });

  test(
      'Given a CRAM connection that carries an enrollment id, when that '
      'enrollment has ended, then a notification closes it as a stats frame '
      'would', () async {
    final String e1 = await enrollment('phone');
    final _Connection connection = apkamConnection(e1)
      ..metadata.authType = AuthType.cram;
    await runMonitor(connection);
    await expire(e1);

    await notify('n1');

    expect(connection.writes, isEmpty);
    expect(connection.closeCount, 1);
  });

  test('A command instead', () async {
    final String e1 = await enrollment('phone');
    final _Connection connection = apkamConnection(e1);
    await runMonitor(connection);
    await expire(e1);

    await UpdateVerbHandler(
      keyValueStore,
      statsNotificationService,
      notificationManager,
      alice,
    ).process('update:public:phone.wavi$alice 1', connection);

    expect(connection.writes, [startsWith('error:AT0028')]);
    expect(connection.closeCount, 1);
  });
}

/// A connection that keeps every write and counts its closes.
class _Connection extends DummyInboundConnection {
  final List<String> writes = <String>[];
  int closeCount = 0;

  @override
  Future<void> write(String data) async {
    writes.add(data);
  }

  @override
  Future<void> close() async {
    closeCount++;
    metadata.isClosed = true;
  }
}
