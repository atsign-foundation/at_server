import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/batch_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/delete_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/keys_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/local_lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_list_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/scan_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/stats_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/sync_progressive_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_verb_handler.dart';
import 'package:at_secondary/src/verb/manager/verb_handler_manager.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:test/test.dart';

import 'test_utils.dart';

/// The atServer's own `local:` records: no client verb names one, and scan
/// lists none.
void main() {
  const String record = 'local:rule.chat@alice';
  const String stored = 'kept';
  const String refusal =
      'local: keys belong to the atServer and no verb reaches them';

  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp();
    await keyValueStore.put(record, AtData()..data = stored);
  });

  tearDown(() async => await verbTestsTearDown());

  Future<void> asCram() async => inboundConnection.metadata
    ..isAuthenticated = true
    ..authType = AuthType.cram
    ..enrollmentId = null;

  Future<void> asEnrolled(Map<String, String> namespaces) async {
    final String enrollmentId =
        await createAndPersistAnEnrollment('chat', 'test', namespaces);
    inboundConnection.metadata
      ..isAuthenticated = true
      ..authType = AuthType.apkam
      ..enrollmentId = enrollmentId;
  }

  Future<void> asRoot() => asEnrolled({'*': 'rw', '__manage': 'rw'});

  Future<void> asChat() => asEnrolled({'chat': 'rw'});

  Future<void> asWavi() => asEnrolled({'wavi': 'rw'});

  Future<Exception> refusalOf(AbstractVerbHandler verb, String command) async {
    Exception? refused;
    try {
      await verb.processInternal(command, inboundConnection);
    } on Exception catch (e) {
      refused = e;
    }
    expect(refused, isNotNull, reason: '"$command" was not refused');
    return refused!;
  }

  Future<String?> codeOf(AbstractVerbHandler verb, String command) async =>
      GlobalExceptionHandler.getInstance()
          .getErrorCode(await refusalOf(verb, command));

  Future<void> expectRefusedAsLocal(
      AbstractVerbHandler verb, String command) async {
    final Exception refused = await refusalOf(verb, command);
    expect(GlobalExceptionHandler.getInstance().getErrorCode(refused), 'AT0009',
        reason: command);
    expect('$refused', contains(refusal), reason: command);
  }

  Future<String?> answer(AbstractVerbHandler verb, String command) async =>
      (await verb.processInternal(command, inboundConnection)).data;

  LocalLookupVerbHandler llookup() =>
      LocalLookupVerbHandler(keyValueStore, enMgr);

  LookupVerbHandler lookup() => LookupVerbHandler(
      keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
      accessLog: atAccessLog);

  ScanVerbHandler scan() =>
      ScanVerbHandler(keyValueStore, mockOutboundClientManager, cacheManager);

  UpdateVerbHandler update() => UpdateVerbHandler(
      keyValueStore, statsNotificationService, notificationManager, alice);

  NotifyVerbHandler notify() =>
      NotifyVerbHandler(keyValueStore, notificationManager);

  BatchVerbHandler batch() => BatchVerbHandler(
      keyValueStore,
      DefaultVerbHandlerManager(
          keyValueStore,
          mockOutboundClientManager,
          cacheManager,
          statsNotificationService,
          notificationManager,
          enMgr,
          alice,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: mockSecondaryAddressFinder));

  String updateJson(String atKey) => 'update:json:${jsonEncode({
            'atKey': atKey,
            'value': 'changed',
            'metadata': Metadata().toJson(),
          })}';

  /// Every record whose stored name begins `local:`, with its value.
  Future<Map<String, String?>> localRecords() async => {
        await for (final String key in await keyValueStore.getKeys())
          if (key.startsWith('local:'))
            key: (await keyValueStore.get(key))!.data
      };

  Future<void> expectOnlyRecordUnchanged() async =>
      expect(await localRecords(), {record: stored});

  Future<void> expectRefusedUpdate(String atKey) async {
    await expectRefusedAsLocal(update(), updateJson(atKey));
    await expectOnlyRecordUnchanged();
  }

  Future<void> expectRefusedLookup(String command) async {
    await expectRefusedAsLocal(
        command.startsWith('llookup') ? llookup() : lookup(), command);
    await expectOnlyRecordUnchanged();
  }

  Future<void> expectEachBatchEntryRefused() async {
    final String? answered = await answer(
        batch(),
        'batch:${jsonEncode([
              {'id': 1, 'command': 'llookup:$record'},
              {'id': 2, 'command': 'lookup:$record'},
              {'id': 3, 'command': updateJson(record)},
            ])}');
    expect([
      for (final entry in jsonDecode(answered!)) entry['response']['error_code']
    ], [
      'AT0009',
      'AT0009',
      'AT0009'
    ]);
    await expectOnlyRecordUnchanged();
  }

  Future<void> expectNotListed(String command) async {
    final List<dynamic> listed = jsonDecode((await answer(scan(), command))!);
    expect(listed, isNot(contains(record)), reason: command);
  }

  group('A command that names a local: key is refused', () {
    setUp(() async => await asRoot());

    for (final String command in [
      'llookup:$record',
      'llookup:all:$record',
      'llookup:meta:$record',
      'llookup:LOCAL:rule.chat@alice',
      'lookup:$record',
    ]) {
      test(command, () async => await expectRefusedLookup(command));
    }

    // NOTE AtKey.getKeyType reads the shared_key names as reserved keys, which
    // an update may write.
    for (final (String row, String atKey) in [
      ('update:json with the atKey $record', record),
      (
        'update:json with the atKey local:shared_key.bob@alice',
        'local:shared_key.bob@alice'
      ),
      (
        'update:json with the atKey local:shared_key.bob@alice after a U+0085'
            ' character',
        '\u0085local:shared_key.bob@alice'
      ),
    ]) {
      test(row, () async => await expectRefusedUpdate(atKey));
    }
  });

  group('The refusal is the same whatever the client logged in with', () {
    for (final (String row, Future<void> Function() connect) in [
      ('CRAM', asCram),
      ('an enrollment holding the chat namespace', asChat),
      ('an enrollment holding the wavi namespace only', asWavi),
    ]) {
      test(row, () async {
        await connect();
        await expectRefusedLookup('llookup:$record');
      });
    }
  });

  test('A batch entry that names a local: key is refused', () async {
    await asRoot();
    await expectEachBatchEntryRefused();
  });

  group('A scan lists no local: key', () {
    setUp(() async => await asRoot());

    for (final String command in [
      'scan',
      'scan:showhidden:true',
      'scan ^local:'
    ]) {
      test(command, () async => await expectNotListed(command));
    }
  });

  group("A key with local: after its beginning is not the atServer's own", () {
    const String key = '@mylocal:phone.chat@alice';

    setUp(() async {
      await asRoot();
      await keyValueStore.put(key, AtData()..data = 'v');
    });

    test('llookup:$key', () async {
      expect(await answer(llookup(), 'llookup:$key'), 'v');
    });

    test('scan', () async {
      expect(jsonDecode((await answer(scan(), 'scan'))!), contains(key));
    });

    test('update:json with the atKey $key', () async {
      await answer(update(), updateJson(key));
      expect((await keyValueStore.get(key))!.data, 'changed');
    });

    test('notify:$key', () async {
      expect(await answer(notify(), 'notify:$key'), isNotNull);
      expect(
          [for (final n in await notifStore.iterate().toList()) n.notification],
          [key]);
    });
  });

  group('Given a local: record, over a root enrollment', () {
    setUp(() async => await asRoot());

    for (final String command in [
      'lookup:all:$record',
      'lookup:bypassCache:true:all:LOCAL:rule.chat@alice',
    ]) {
      test('when "$command" names it, then it is refused', () async {
        await expectRefusedLookup(command);
      });
    }

    test(
        'when update:json names LOCAL:shared_key.bob@alice, then it is refused'
        ' and nothing is written', () async {
      await expectRefusedUpdate('LOCAL:shared_key.bob@alice');
    });

    test(
        'when delete: or update: names it, then it is refused as bad syntax and'
        ' unchanged', () async {
      expect(
          await codeOf(
              DeleteVerbHandler(
                  keyValueStore, statsNotificationService, notificationManager),
              'delete:$record'),
          'AT0003');
      expect(await codeOf(update(), 'update:$record changed'), 'AT0003');
      await expectOnlyRecordUnchanged();
    });

    test('when a key with no local: prefix is looked up, then it answers',
        () async {
      await keyValueStore.put('status.chat$alice', AtData()..data = 'v');
      expect(await answer(llookup(), 'llookup:status.chat$alice'), 'v');
    });

    test(
        'when the commit log is listed, then the record is not in it, and an'
        ' ordinary key is', () async {
      await keyValueStore.put('status.chat$alice', AtData()..data = 'v');
      for (final (AbstractVerbHandler verb, String command) in [
        (scan(), 'scan:cl'),
        (
          SyncProgressiveVerbHandler(keyValueStore, commitLog: atCommitLog),
          'sync:from:-1'
        ),
        (StatsVerbHandler(keyValueStore), 'stats:15'),
      ]) {
        final String? listed = await answer(verb, command);
        expect(listed, contains('status.chat$alice'), reason: command);
        expect(listed, isNot(contains(record)), reason: command);
      }
    });

    test('when keys:get names it, then it is refused', () async {
      expect(
          await codeOf(KeysVerbHandler(keyValueStore, enMgr, alice),
              'keys:get:keyName:$record'),
          'AT0009');
    });

    test(
        'when keys:get names a local: key that does not exist, then it is'
        ' refused as one that does', () async {
      expect(
          await codeOf(KeysVerbHandler(keyValueStore, enMgr, alice),
              'keys:get:keyName:local:photos.chat$alice'),
          'AT0009');
    });

    test('when the client notifies a key named local:, then it is refused',
        () async {
      expect(await codeOf(notify(), 'notify:@bob:$record'), 'AT0003');
      expect(await notifStore.iterate().toList(), isEmpty);
    });
  });

  group('Given a key that has local: after its beginning', () {
    setUp(() async => await asRoot());

    for (final String key in [
      '@bob:local:phone.chat@alice',
      'public:local:phone.chat@alice',
      'cached:local:phone.chat@alice',
    ]) {
      test('when $key is looked up, then it is answered as a key not found',
          () async {
        expect(await codeOf(llookup(), 'llookup:$key'), 'AT0015');
      });
    }
  });

  group('Given a received notification whose key has a part named local', () {
    setUp(() async {
      await notificationManager.notify((AtNotificationBuilder()
            ..id = 'n1'
            ..fromAtSign = bob
            ..toAtSign = alice
            ..notification = '@alice:x:local:y.photos@bob'
            ..type = NotificationType.received
            ..opType = OperationType.update)
          .build());
    });

    for (final (String name, Future<void> Function() connect) in [
      ('CRAM', asCram),
      ('a root enrollment', asRoot),
    ]) {
      test('when notify:list is sent over $name, then it lists it', () async {
        await connect();
        final String? listed = await answer(
            NotifyListVerbHandler(keyValueStore, notificationManager),
            'notify:list');
        expect([for (final n in jsonDecode(listed!)) n['id']], ['n1']);
      });
    }
  });
}
