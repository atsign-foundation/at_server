import 'dart:async';

import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/notification/notification_manager_impl.dart';
import 'package:at_secondary/src/notification/stats_notification_service.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/delete_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_meta_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_verb_handler.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart' show Connection, aliceClient;
import 'failing_put_key_store.dart';
import 'hold.dart';
import 'test_utils.dart';

/// An update, an update:meta and a delete of one record take turns.
///
/// Catalogue: features/keys/record_change_turns.feature
void main() {
  final String key = '$bob:phone.wavi$alice';

  setUpAll(() async => await verbTestsSetUpAll());

  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('${backend.name}: Given @alice holds a record for @bob with a ttr',
        () {
      late _HeldStore store;
      late NotificationManager manager;
      late UpdateVerbHandler updates;
      late UpdateMetaVerbHandler metaUpdates;
      late DeleteVerbHandler deletes;

      setUp(() async {
        await verbTestsSetUp(backend: backend);
        store = _HeldStore(keyValueStore);
        manager = NotificationManager(
            alice, notifStore, MockNotifyConnectionsPool());
        addTearDown(manager.close);
        updates =
            UpdateVerbHandler(store, statsNotificationService, manager, alice);
        metaUpdates = UpdateMetaVerbHandler(
            store, statsNotificationService, manager, alice);
        deletes = DeleteVerbHandler(store, statsNotificationService, manager);
      });

      tearDown(() async => await verbTestsTearDown());

      /// Sends [command] as alice's client and returns the answer.
      Future<String> client(AbstractVerbHandler verb, String command) async {
        final Connection connection = aliceClient();
        await verb.process(command, connection);
        return connection.writes.join().split('\n').first;
      }

      /// Completes when [second] has ended or waits for its turn.
      Future<void> endedOrWaiting(Future<void> second) async {
        bool ended = false;
        unawaited(second.whenComplete(() => ended = true));
        while (!ended && manager.recordLocks.usersOf(key) < 2) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      test(
          'when a delete arrives after an update has read the record, then the'
          ' delete follows the update and the record is gone', () async {
        await client(updates, 'update:ttr:-1:ccd:true:$key v1');

        final Hold read = store.holdNextGetMeta();
        final Future<String> updating =
            client(updates, 'update:$bob:PHONE.wavi$alice v2');
        await read.reached;
        final Future<String> deleting = client(deletes, 'delete:$key');
        await endedOrWaiting(deleting);
        read.release();

        expect(await updating, startsWith('data:'));
        expect(await deleting, startsWith('data:'));
        final AtData? held =
            await store.exists(key) ? await store.get(key) : null;
        expect((held?.data, held?.metaData?.ttr), (null, null));
        expect(manager.recordLocks.inUse, 0);
      });

      test(
          'when a delete arrives after an update:meta has read the record, then'
          ' the delete follows it and the record is gone', () async {
        await client(updates, 'update:ttr:-1:ccd:true:$key v1');

        final Hold read = store.holdNextGetMeta();
        final Future<String> updating =
            client(metaUpdates, 'update:meta:$key:ttr:1000');
        await read.reached;
        final Future<String> deleting = client(deletes, 'delete:$key');
        await endedOrWaiting(deleting);
        read.release();

        expect(await updating, startsWith('data:'));
        expect(await deleting, startsWith('data:'));
        expect(await store.exists(key), isFalse);
        expect(manager.recordLocks.inUse, 0);
      });

      test(
          'when an update arrives before a delete has removed the record, then'
          ' the update follows the delete', () async {
        await client(updates, 'update:ttr:-1:ccd:true:$key v1');

        final Hold removal = store.holdNextRemove();
        final Future<String> deleting = client(deletes, 'delete:$key');
        await removal.reached;
        final Future<String> updating = client(updates, 'update:$key v2');
        await endedOrWaiting(updating);
        removal.release();

        expect(await deleting, startsWith('data:'));
        expect(await updating, startsWith('data:'));
        final AtData? held = await store.get(key);
        expect((held?.data, held?.metaData?.ttr), ('v2', null));
        expect(manager.recordLocks.inUse, 0);
      });

      test(
          'when a delete of another record arrives while an update is under'
          ' way, then it does not wait for the update', () async {
        final String other = '$bob:email.wavi$alice';
        await client(updates, 'update:$other v1');

        final Hold read = store.holdNextGetMeta();
        final Future<String> updating = client(updates, 'update:$key v2');
        await read.reached;
        expect(await client(deletes, 'delete:$other'), startsWith('data:'));
        expect(await store.exists(other), isFalse);
        read.release();

        expect(await updating, startsWith('data:'));
        expect(manager.recordLocks.inUse, 0);
      });

      test(
          'when a delete has waited for an update and a delete of another'
          ' record has run meanwhile, then it announces its own commit id',
          () async {
        final _AnnouncedCommits announced = _AnnouncedCommits();
        final UpdateVerbHandler updates =
            UpdateVerbHandler(store, announced, manager, alice);
        final DeleteVerbHandler deletes =
            DeleteVerbHandler(store, announced, manager);
        final String other = '$bob:email.wavi$alice';
        await client(updates, 'update:$key v1');
        await client(updates, 'update:$other v1');

        final Hold read = store.holdNextGetMeta();
        final Future<String> updating = client(updates, 'update:$key v2');
        await read.reached;
        final Future<String> deleting = client(deletes, 'delete:$key');
        await endedOrWaiting(deleting);
        await client(deletes, 'delete:$other');
        read.release();
        await updating;

        final String answer = await deleting;
        expect(announced.ids, contains(answer.substring('data:'.length)));
      });
    });
  }
}

/// A keystore that can hold the answer of one [getMeta], and one [remove]
/// before it is made.
class _HeldStore extends FailingPutKeyStore {
  _HeldStore(super.inner);

  Hold? _hold;
  Hold? _removal;

  Hold holdNextGetMeta() => _hold = Hold();

  Hold holdNextRemove() => _removal = Hold();

  @override
  Future<int?> remove(String key,
      {bool skipCommit = false, DateTime? deletedAt}) async {
    final Hold? hold = _removal;
    _removal = null;
    await hold?.wait();
    return super.remove(key, skipCommit: skipCommit, deletedAt: deletedAt);
  }

  @override
  Future<AtMetaData?> getMeta(String key) async {
    final AtMetaData? answer = await super.getMeta(key);
    final Hold? hold = _hold;
    _hold = null;
    await hold?.wait();
    return answer;
  }
}

/// Keeps the commit ids it is asked to announce to monitors.
class _AnnouncedCommits extends StatsNotificationService {
  final List<String?> ids = [];

  @override
  Future<void> writeStatsToMonitor(
      {String? latestCommitID, String? operationType}) async {
    ids.add(latestCommitID);
  }
}
