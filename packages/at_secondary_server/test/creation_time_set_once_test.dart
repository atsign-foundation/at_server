// The scenarios of features/keys/creation_time_set_once.feature.

import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/verb/handler/delete_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_meta_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:test/test.dart';

import 'test_utils.dart';

void main() {
  const wire2020 = '2020-01-01T00:00:00Z';
  const wire2024 = '2024-06-01T00:00:00Z';
  final time2020 = DateTime.utc(2020);
  final time2024 = DateTime.utc(2024, 6);

  late UpdateVerbHandler updateHandler;
  late UpdateMetaVerbHandler updateMetaHandler;

  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp();
    updateHandler = UpdateVerbHandler(
        keyValueStore, statsNotificationService, notificationManager, alice);
    updateMetaHandler = UpdateMetaVerbHandler(
        keyValueStore, statsNotificationService, notificationManager, alice);
    inboundConnection.metadata.isAuthenticated = true;
    inboundConnection.metadata.authType = AuthType.cram;
  });

  tearDown(() async => await verbTestsTearDown());

  final key = 'phone.wavi$alice';

  Future<AtMetaData> metaOf(String atKey) async =>
      (await keyValueStore.getMeta(atKey))!;

  /// Sends [verb] for [key], stating [cAt]; `update` and `update:json` write
  /// [value], and `update:meta` sets isEncrypted.
  Future<void> send(String verb, String cAt, {String value = 'v1'}) {
    switch (verb) {
      case 'update':
        return updateHandler.process(
            'update:cAt:$cAt:$key $value', inboundConnection);
      case 'update:meta':
        return updateMetaHandler.process(
            'update:meta:$key:cAt:$cAt:isEncrypted:true', inboundConnection);
      case 'update:json':
        final document = jsonEncode({
          'atKey': 'phone.wavi',
          'value': value,
          'sharedBy': alice,
          'metadata': (Metadata()..createdAt = DateTime.parse(cAt)).toJson(),
        });
        return updateHandler.process(
            'update:json:$document', inboundConnection);
      default:
        throw ArgumentError.value(verb, 'verb');
    }
  }

  for (final verb in ['update', 'update:meta', 'update:json']) {
    test(
        'An update that creates a record stores the creation time it states: '
        '$verb', () async {
      expect(keyValueStore.getMeta(key), completion(isNull));

      await send(verb, wire2020);

      expect((await metaOf(key)).createdAt, time2020);
    });
  }

  for (final verb in ['update', 'update:meta', 'update:json']) {
    test(
        'An update of a record the atServer holds keeps its creation time: '
        '$verb', () async {
      await send('update', wire2020);
      final created = atCommitLog.getLatestCommitEntry(key)!.commitId!;

      await send(verb, wire2024, value: 'v2');

      final answered = atCommitLog.getLatestCommitEntry(key)!.commitId!;
      expect(answered, greaterThan(created));
      expect(inboundConnection.lastWrittenData, startsWith('data:$answered\n'));
      final meta = await metaOf(key);
      expect(meta.createdAt, time2020);
      if (verb == 'update:meta') {
        expect(meta.isEncrypted, isTrue);
      } else {
        expect((await keyValueStore.get(key))!.data, 'v2');
      }
    });
  }

  for (final gone in ['been deleted', 'expired']) {
    test('After a record is gone, the next update creates it: $gone', () async {
      if (gone == 'been deleted') {
        await send('update', wire2020);
        await DeleteVerbHandler(
                keyValueStore, statsNotificationService, notificationManager)
            .process('delete:$key', inboundConnection);
        expect(await keyValueStore.exists(key), isFalse);
      } else {
        await updateHandler.process(
            'update:cAt:$wire2020:eAt:2021-01-01T00:00:00Z:$key v1',
            inboundConnection);
        expect(await keyValueStore.exists(key), isTrue,
            reason: 'expired and not yet swept');
      }

      await send('update', wire2024, value: 'v2');

      expect((await metaOf(key)).createdAt, time2024);
    });
  }

  test('A cached copy takes the creation time its owner states', () async {
    final notifyHandler = NotifyVerbHandler(keyValueStore, notificationManager);
    inboundConnection.metadata.isAuthenticated = false;
    inboundConnection.metadata.isPolAuthenticated = true;
    inboundConnection.metadata.fromAtSign = bob;
    final cachedKey = 'cached:$alice:phone.wavi$bob';
    Future<void> notified(String id, String cAt) => notifyHandler.process(
        'notify:id:$id:update:messageType:key:ttr:100000:cAt:$cAt'
        ':$alice:phone.wavi$bob:hello',
        inboundConnection);
    await notified('n1', wire2020);
    expect((await metaOf(cachedKey)).createdAt, time2020);

    await notified('n2', wire2024);

    expect((await metaOf(cachedKey)).createdAt, time2024);
  });
}
