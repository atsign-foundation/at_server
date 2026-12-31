import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_manager.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'test_utils.dart';

/// Catalogue: features/monitor/monitor_needs_enrollment.feature
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await setUpAtSignBound();
    atServer.inboundConnectionManager =
        InboundConnectionManager(serverAtSign: alice, poolSize: 3);
    atServer.statsNotificationService.currentAtSign = alice;
  });

  tearDown(() async => await verbTestsTearDown());

  /// @alice's logged-in client's connection, in the pool, carrying
  /// [enrollmentId].
  _MonitoringClient client({String? enrollmentId}) {
    final _MonitoringClient connection = _MonitoringClient();
    connection.metadata.enrollmentId = enrollmentId;
    atServer.inboundConnectionManager.pool.add(connection);
    return connection;
  }

  /// Queues a notification from @bob for a monitor, then writes stats.
  Future<void> pushNotificationAndStats() async {
    notificationManager.enqueue((AtNotificationBuilder()
          ..id = 'n1'
          ..fromAtSign = bob
          ..toAtSign = alice
          ..notification = '@alice:phone.wavi@bob'
          ..notificationDateTime = DateTime.now()
          ..type = NotificationType.received)
        .build());
    await notificationManager.monitorsIdle;
    await atServer.statsNotificationService
        .writeStatsToMonitor(latestCommitID: '7', operationType: 'update');
  }

  test('A connection that carries no enrollment id cannot start a monitor',
      () async {
    final _MonitoringClient connection = client();

    await send('monitor', connection);

    expect(connection.writes.single, startsWith('error:AT0009'));
    expect(connection.closeCount, 0);
    await pushNotificationAndStats();
    expect(connection.writes, hasLength(1));
  });

  test('A connection that carries an enrollment id starts a monitor', () async {
    final _MonitoringClient connection = client(
        enrollmentId: await createAndPersistAnEnrollment(
            'chat', 'desk', {'wavi': 'rw'}));

    await send('monitor', connection);

    expect(connection.isMonitor, isTrue);
    expect(connection.closeCount, 0);
    await pushNotificationAndStats();
    expect(connection.writes.where((w) => w.isNotEmpty), [
      contains('"id":"n1"'),
      contains('statsNotification.$alice'),
    ]);
  });
}

/// A logged-in client's connection that can be put into monitor mode.
class _MonitoringClient extends Connection {
  _MonitoringClient() : super(aliceClient().metadata);

  bool? _isMonitor;

  @override
  bool? get isMonitor => _isMonitor;

  @override
  set isMonitor(bool? value) => _isMonitor = value;
}
