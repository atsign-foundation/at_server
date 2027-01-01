import 'dart:convert';

import 'package:at_demo_data/at_demo_data.dart';
import 'package:at_functional_test/conf/config_util.dart';
import 'package:at_functional_test/connection/outbound_connection_wrapper.dart';
import 'package:at_functional_test/utils/apkam_keys.dart';
import 'package:at_functional_test/utils/encryption_util.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'pol_peer.dart';

/// Catalogue: features/keys/update_expect.feature
void main() {
  final String atSign =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignName'];
  final String host =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignUrl'];
  final int port =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignPort'];
  final String bob =
      ConfigUtil.getYaml()!['secondAtSignServer']['secondAtSignName'];

  const String notMet = 'error:{"errorCode":"AT0036","errorDescription":'
      '"Update expectation not met : the record is not as this update expects"}';
  final Matcher committed = matches(RegExp(r'^data:\d+$'));
  Matcher error(String code) => startsWith('error:{"errorCode":"$code",');

  /// An authenticated client of [of]'s atServer, closed when the test ends.
  Future<OutboundConnectionFactory> client([String? of]) async {
    final OutboundConnectionFactory connection = await clientOf(of ?? atSign);
    addTearDown(connection.close);
    return connection;
  }

  /// A connection to [atSign]'s atServer that has not authenticated.
  Future<OutboundConnectionFactory> connect() async {
    final OutboundConnectionFactory connection =
        await OutboundConnectionFactory()
            .initiateConnectionWithListener(atSign, host, port);
    addTearDown(connection.close);
    return connection;
  }

  String runUnique(String name) => '$name-${const Uuid().v4().substring(0, 8)}';

  /// A key of [atSign]'s that no other test, or earlier run, has used.
  String unique(String name) => '${runUnique(name)}.wavi$atSign';

  dynamic dataOf(String answer) {
    expect(answer, startsWith('data:'));
    return jsonDecode(answer.substring('data:'.length));
  }

  Future<Map<String, dynamic>> lookupAll(
          OutboundConnectionFactory on, String key) async =>
      dataOf(await on.sendRequestToServer('llookup:all:$key'));

  Future<void> expectStored(
      OutboundConnectionFactory on, String key, String value,
      {required int version, String? reason}) async {
    final Map<String, dynamic> record = await lookupAll(on, key);
    expect(record['data'], value, reason: reason ?? key);
    expect(record['metaData']['version'], version, reason: reason ?? key);
  }

  Future<void> expectNoRecord(OutboundConnectionFactory on, String key,
          {String? reason}) async =>
      expect(await on.sendRequestToServer('llookup:$key'), error('AT0015'),
          reason: reason ?? key);

  /// Sends [command], which the atServer must store.
  Future<void> store(OutboundConnectionFactory on, String command) async =>
      expect(await on.sendRequestToServer(command), committed, reason: command);

  Future<int> latestCommitId(OutboundConnectionFactory on) async =>
      int.parse(dataOf(await on.sendRequestToServer('stats:3'))[0]['value']);

  /// The entries for [key] in a sync from [commitId], filtered to the key.
  Future<List<dynamic>> syncedFrom(
          OutboundConnectionFactory on, int commitId, String key) async =>
      [
        for (final entry in dataOf(await on.sendRequestToServer(
            'sync:from:$commitId:limit:50:${key.split('.').first}')))
          if (entry['atKey'] == key) entry
      ];

  /// A key holding [value] in a record whose ttl has passed and which the
  /// atServer still stores: llookup answers `data:null` for such a record,
  /// and an error once it has been removed.
  Future<String> expiredButStored(
      OutboundConnectionFactory on, String value) async {
    // NOTE the expired-keys pass may remove a record before it is seen to
    // have expired, so a removed one is replaced by another.
    for (int record = 0; record < 3; record++) {
      final String key = unique('lease');
      await store(on, 'update:ttl:1000:$key $value');
      String answer = await on.sendRequestToServer('llookup:$key');
      for (int poll = 0; answer == 'data:$value' && poll < 100; poll++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        answer = await on.sendRequestToServer('llookup:$key');
      }
      if (answer == 'data:null') return key;
      expect(answer, error('AT0015'), reason: key);
    }
    fail('no expired record was seen still stored');
  }

  /// A client of [atSign]'s atServer enrolled for [namespaces] alone.
  Future<OutboundConnectionFactory> enrolled(OutboundConnectionFactory approver,
      Map<String, String> namespaces) async {
    final ApkamKeys keys = mintApkamKeys();
    final String name = runUnique('expect');
    final String otp = (await approver.sendRequestToServer('otp:get'))
        .replaceFirst('data:', '');
    final String enrollmentId = dataOf(await (await connect())
        .sendRequestToServer('enroll:request:${jsonEncode({
          'appName': name,
          'deviceName': name,
          'namespaces': namespaces,
          'otp': otp,
          'apkamPublicKey': keys.publicKey,
          'encryptedAPKAMSymmetricKey': EncryptionUtil.encryptKey(
              apkamSymmetricKeyMap[atSign]!, encryptionPublicKeyMap[atSign]!)
        })}'))['enrollmentId'];
    final String approved =
        await approver.sendRequestToServer('enroll:approve:${jsonEncode({
          'enrollmentId': enrollmentId,
          'encryptedDefaultEncryptionPrivateKey': EncryptionUtil.encryptValue(
              encryptionPrivateKeyMap[atSign]!, apkamSymmetricKeyMap[atSign]!),
          'encryptedDefaultSelfEncryptionKey': EncryptionUtil.encryptValue(
              aesKeyMap[atSign]!, apkamSymmetricKeyMap[atSign]!)
        })}');
    expect(dataOf(approved)['status'], 'approved');
    final OutboundConnectionFactory connection = await connect();
    expect(
        await connection.authenticateConnection(
            authType: AuthType.apkam,
            enrollmentId: enrollmentId,
            privateKey: keys.privateKey),
        'data:success');
    return connection;
  }

  test('expect none stores a record that does not exist', () async {
    final OutboundConnectionFactory alice = await client();
    final String key = unique('phone');
    await expectNoRecord(alice, key);

    expect(await alice.sendRequestToServer('update:expect:none:$key 123'),
        committed);

    await expectStored(alice, key, '123', version: 0);
  });

  test('expect none is refused when a record exists', () async {
    final OutboundConnectionFactory alice = await client();
    final String key = unique('phone');
    await store(alice, 'update:$key 123');

    expect(
        await alice.sendRequestToServer('update:expect:none:$key 456'), notMet);

    // NOTE read on the refused connection, which stays open.
    await expectStored(alice, key, '123', version: 0);
  });

  test('expect a version stores the update when the record is at that version',
      () async {
    final OutboundConnectionFactory alice = await client();
    final String key = unique('phone');
    await store(alice, 'update:$key 123');

    expect(
        await alice.sendRequestToServer('update:expect:0:$key 456'), committed);

    await expectStored(alice, key, '456', version: 1);
  });

  test('expect a version is refused when the record has moved on', () async {
    final OutboundConnectionFactory alice = await client();
    final String key = unique('phone');
    await store(alice, 'update:$key 123');
    await store(alice, 'update:$key 456');

    expect(await alice.sendRequestToServer('update:expect:0:$key 789'), notMet);

    await expectStored(alice, key, '456', version: 1);
  });

  test('expect a version is refused when no record exists', () async {
    final OutboundConnectionFactory alice = await client();
    final String key = unique('phone');

    expect(await alice.sendRequestToServer('update:expect:0:$key 123'), notMet);

    await expectNoRecord(alice, key);
  });

  test('a refused update leaves nothing for a sync to fetch', () async {
    final OutboundConnectionFactory alice = await client();
    final String key = unique('phone');
    await store(alice, 'update:$key 123');
    await store(alice, 'update:$key 456');
    final int latest = await latestCommitId(alice);

    expect(await alice.sendRequestToServer('update:expect:0:$key 789'), notMet);

    expect(await syncedFrom(alice, latest, key), isEmpty);

    await store(alice, 'update:expect:1:$key 789');
    expect(await syncedFrom(alice, latest, key), hasLength(1),
        reason: 'the same sync fetches a stored update');
  });

  test('a change to the metadata alone moves the version', () async {
    final OutboundConnectionFactory alice = await client();
    final String key = unique('phone');
    await store(alice, 'update:$key 123');
    await store(alice, 'update:meta:$key:ttr:10');

    expect(await alice.sendRequestToServer('update:expect:0:$key 456'), notMet);

    await expectStored(alice, key, '123', version: 1);
  });

  test('an update with expect takes the metadata an update without it takes',
      () async {
    final OutboundConnectionFactory alice = await client();
    final String key = 'public:__nskey.${runUnique('expect')}$atSign';
    await store(alice, 'update:$key one');
    await store(alice, 'update:$key two');
    await store(alice, 'update:$key three');
    await expectStored(alice, key, 'three', version: 2);

    expect(
        await alice.sendRequestToServer(
            'update:nc:expect:2:ttr:10:uAt:2026-12-01T00:00:00.000Z:$key abc'),
        'data:-1');

    final Map<String, dynamic> record = await lookupAll(alice, key);
    expect(record['data'], 'abc');
    expect(record['metaData']['version'], 3);
    expect(record['metaData']['ttr'], 10);
    expect(DateTime.parse(record['metaData']['updatedAt']),
        DateTime.utc(2026, 12, 1));
  });

  test('a record that is removed and stored again starts at version 0',
      () async {
    final OutboundConnectionFactory alice = await client();
    final String key = unique('phone');
    await store(alice, 'update:$key 123');
    await expectStored(alice, key, '123', version: 0);
    await store(alice, 'delete:$key');
    await store(alice, 'update:$key 999');

    expect(
        await alice.sendRequestToServer('update:expect:0:$key 456'), committed);

    await expectStored(alice, key, '456', version: 1);
  });

  test('a record whose expiry has passed counts as no record', () async {
    // NOTE the expired-keys pass may remove the record before the update
    // arrives, so this holds the answer for a record expired or removed.
    final OutboundConnectionFactory alice = await client();
    final String key = await expiredButStored(alice, 'alice');

    expect(
        await alice
            .sendRequestToServer('update:expect:none:ttl:30000:$key bob'),
        committed);

    await expectStored(alice, key, 'bob', version: 0);
  });

  test('a version is not expected of a record whose expiry has passed',
      () async {
    // NOTE the expired-keys pass may remove the record before the update
    // arrives, so this holds the answer for a record expired or removed.
    final OutboundConnectionFactory alice = await client();
    final String key = await expiredButStored(alice, 'alice');

    expect(
        await alice.sendRequestToServer('update:expect:0:ttl:30000:$key carol'),
        notMet);

    expect(await alice.sendRequestToServer('llookup:$key'),
        anyOf('data:null', error('AT0015')));
  });

  test(
      'a client without write access to the key is refused as an update without expect is',
      () async {
    final OutboundConnectionFactory alice = await client();
    final OutboundConnectionFactory other =
        await enrolled(alice, {'buzz': 'rw'});

    for (final (bool exists, String expected) in [
      (false, 'none'),
      (true, 'none'),
      (true, '0'),
      (true, '7'),
    ]) {
      final String row = '${exists ? 'a record at version 0' : 'no record'}, '
          'update:expect:$expected:';
      final String key = unique('phone');
      if (exists) await store(alice, 'update:$key old');

      final String answer =
          await other.sendRequestToServer('update:expect:$expected:$key 123');

      expect(answer, error('AT0009'), reason: row);
      expect(answer, await other.sendRequestToServer('update:$key 123'),
          reason: row);
      if (exists) {
        await expectStored(alice, key, 'old', version: 0, reason: row);
      } else {
        await expectNoRecord(alice, key, reason: row);
      }
    }
  });

  test('a refused update of a shared record notifies nobody', () async {
    final OutboundConnectionFactory alice = await client();
    final OutboundConnectionFactory bobs = await client(bob);
    final String name = runUnique('shared');
    final String key = '$bob:$name.wavi$atSign';

    await store(alice, 'update:ttr:86400:$key 123');
    await store(alice, 'update:$key 456');

    expect(await alice.sendRequestToServer('update:expect:0:$key 789'), notMet);
    await store(alice, 'update:expect:1:$key control');

    const Set<String> stored = {'123', '456', 'control'};
    List<dynamic> received = [];
    for (int poll = 0;
        poll < 60 && !received.toSet().containsAll(stored);
        poll++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      final String answer = await bobs.sendRequestToServer('notify:list:$name');
      received = answer == 'data:null'
          ? []
          : [for (final entry in dataOf(answer)) entry['value']];
    }
    expect(received, unorderedEquals(stored),
        reason: 'each stored update is received once, and the refused one not');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('an update sent again after it was stored is refused', () async {
    final OutboundConnectionFactory alice = await client();
    final String key = unique('phone');
    await store(alice, 'update:$key 123');
    final String command = 'update:expect:0:$key 456';
    await store(alice, command);

    expect(await alice.sendRequestToServer(command), notMet);

    await expectStored(alice, key, '456', version: 1);
  });

  test('a refused update is an error entry in a batch', () async {
    final OutboundConnectionFactory alice = await client();
    final String key = unique('phone');
    await store(alice, 'update:$key 123');
    await store(alice, 'update:$key 456');

    final String answer = await alice.sendRequestToServer('batch:${jsonEncode([
          {'id': 1, 'command': 'update:expect:0:$key 789'},
          {'id': 2, 'command': 'llookup:$key'}
        ])}');

    expect(dataOf(answer), [
      {
        'id': 1,
        'response': {
          'error_code': 'AT0036',
          'error_message': 'Update expectation not met'
        }
      },
      {
        'id': 2,
        'response': {'data': '456'}
      }
    ]);
  });
}
