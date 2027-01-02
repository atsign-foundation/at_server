import 'dart:convert';
import 'dart:io';

import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/server/at_secondary_config.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'test_utils.dart';

/// Catalogue: features/stats/stats_for_an_enrollment.feature
void main() {
  /// The id of every stat.
  final List<String> everyStat = [
    for (var i = 1; i <= 17; i++)
      if (i != 15) '$i'
  ];

  /// A connection authenticated as an enrollment holding [namespace].
  Future<Connection> enrolled(String namespace) async =>
      Connection(InboundConnectionMetadata()
        ..isAuthenticated = true
        ..authType = AuthType.apkam
        ..enrollmentId = await createAndPersistAnEnrollment(
            'wavi', 'pixel', {namespace: 'rw'}));

  Future<Connection> holdingWavi() => enrolled('wavi');
  Future<Connection> holdingEverything() => enrolled('*');
  Future<Connection> cram() async => aliceClient();

  /// The entries of the stats answer last written to [connection].
  List<dynamic> entries(Connection connection) {
    final String answer = connection.writes.last;
    expect(answer, startsWith('data:'));
    return jsonDecode(answer.substring(5, answer.indexOf('\n')))
        as List<dynamic>;
  }

  List<dynamic> ids(Connection connection) =>
      [for (final entry in entries(connection)) entry['id']];

  void expectRefused(Connection connection, String code) {
    expect(connection.writes, [startsWith('error:$code')]);
    expect(connection.closeCount, 0);
  }

  /// Supplies what a stat reads beyond the store: the count of outbound
  /// connections, a login in the access log and the storage directory.
  Future<void> supplyWhatEveryStatReads() async {
    when(() => mockOutboundClientManager.getActiveConnectionSize())
        .thenReturn(0);
    await atAccessLog.insert(alice, 'pkam');
    final Directory storage = Directory(AtSecondaryConfig.storagePath);
    if (!storage.existsSync()) {
      storage.createSync(recursive: true);
      addTearDown(() => storage.deleteSync(recursive: true));
    }
  }

  setUpAll(() async => await verbTestsSetUpAll());

  group('stats for an enrollment:', () {
    setUp(() async => await setUpAtSignBound());
    tearDown(() async => await verbTestsTearDown());

    group('An enrollment without * is refused a stat about the whole atSign',
        () {
      for (final String id in everyStat) {
        if (id == '3' || id == '7') continue;
        test(id, () async {
          final Connection connection = await holdingWavi();

          await send('stats:$id', connection);

          expectRefused(connection, 'AT0009');
        });
      }
    });

    test('A list naming a stat the enrollment may not read is refused whole',
        () async {
      final Connection connection = await holdingWavi();

      await send('stats:3,11', connection);

      expectRefused(connection, 'AT0009');
      expect(connection.writes.single, isNot(contains('lastCommitID')));
    });

    test('An enrollment without * reads the atServer\'s version', () async {
      final Connection connection = await holdingWavi();

      await send('stats:7', connection);

      expect(AtSecondaryConfig.secondaryServerVersion, isNotNull);
      expect(entries(connection).single['value'],
          AtSecondaryConfig.secondaryServerVersion);
    });

    group('stats with no id answers the stats the connection may read', () {
      for (final (
            String connection,
            String described,
            Future<Connection> Function() connected,
            List<String> expected
          ) in [
        (
          'a connection authenticated as an enrollment holding wavi',
          '3 and 7',
          holdingWavi,
          ['3', '7']
        ),
        (
          'a connection authenticated as an enrollment holding *',
          '1 to 14, 16 and 17',
          holdingEverything,
          everyStat
        ),
        ('a CRAM connection', '1 to 14, 16 and 17', cram, everyStat),
      ]) {
        test('$connection, $described', () async {
          await supplyWhatEveryStatReads();
          final Connection client = await connected();

          await send('stats', client);

          expect(ids(client), expected);
        });
      }
    });

    group(
        'An enrollment holding * and a CRAM connection read any stat by its id',
        () {
      for (final (String connection, Future<Connection> Function() connected)
          in [
        (
          'a connection authenticated as an enrollment holding *',
          holdingEverything
        ),
        ('a CRAM connection', cram),
      ]) {
        test(connection, () async {
          final Connection client = await connected();

          await send('stats:5,6,11,17', client);

          expect(ids(client), ['5', '6', '11', '17']);
        });
      }
    });

    group(
        'An id that is not a stat answers AT0003 on any connection that has logged in',
        () {
      for (final (
            String connection,
            String command,
            Future<Connection> Function() connected
          ) in [
        (
          'a connection authenticated as an enrollment holding *',
          'stats:15',
          holdingEverything
        ),
        (
          'a connection authenticated as an enrollment holding *',
          'stats:15:wavi',
          holdingEverything
        ),
        (
          'a connection authenticated as an enrollment holding *',
          'stats:3,15',
          holdingEverything
        ),
        ('a CRAM connection', 'stats:15', cram),
        (
          'a connection authenticated as an enrollment holding wavi',
          'stats:15',
          holdingWavi
        ),
        (
          'a connection authenticated as an enrollment holding wavi',
          'stats:18',
          holdingWavi
        ),
      ]) {
        test('$connection, $command', () async {
          final Connection client = await connected();

          await send(command, client);

          expectRefused(client, 'AT0003');
        });
      }
    });
  });

  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('${backend.name}:', () {
      setUp(() async => await setUpAtSignBound(backend: backend));
      tearDown(() async => await verbTestsTearDown());

      test(
          'An enrollment without * reads the highest commit id among the entries sync:from would send it',
          () async {
        final int wavi = (await keyValueStore.put(
            'phone.wavi@alice', AtData()..data = '1'))!;
        final int buzz = (await keyValueStore.put(
            'phone.buzz@alice', AtData()..data = '2'))!;
        expect(buzz, greaterThan(wavi),
            reason: 'control: the entry outside wavi is the newer one');
        final Connection connection = await holdingWavi();

        await send('stats:3', connection);

        expect(entries(connection).single['value'], '$wavi');
      });
    });
  }
}
