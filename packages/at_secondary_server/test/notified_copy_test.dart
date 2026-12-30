import 'dart:async';

import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_verb_handler.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart' show Connection, aliceClient, peer;
import 'test_utils.dart';

/// Catalogue: features/caching/notified_copy.feature
void main() {
  final String phone = 'phone.wavi$bob';
  const String t1 = '2026-01-01T00:00:01.000Z';
  const String t2 = '2026-01-01T00:00:02.000Z';

  setUpAll(() async => await verbTestsSetUpAll());

  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group(backend.name, () {
      late NotifyVerbHandler handler;
      late RecordingMonitorSink monitor;

      setUp(() async {
        await verbTestsSetUp(backend: backend);
        handler = NotifyVerbHandler(keyValueStore, notificationManager);
        notificationManager.addMonitor(monitor = RecordingMonitorSink());
      });

      tearDown(() async => await verbTestsTearDown());

      /// Sends [command] to [verb] on [connection] and returns the answer.
      Future<String> send(AbstractVerbHandler verb, String command,
          Connection connection) async {
        try {
          await verb.process(command, connection);
        } on Exception catch (e) {
          await GlobalExceptionHandler.getInstance()
              .handle(e, atConnection: connection);
        }
        return connection.writes.join().split('\n').first;
      }

      /// Sends [command] as bob's atServer does and returns the answer.
      Future<String> deliver(String command) =>
          send(handler, command, peer(bob));

      Future<String> update(
              String id, String record, String value, String updatedAt) =>
          deliver('notify:id:$id:update:messageType:key:ttr:-1:ccd:true'
              ':uAt:$updatedAt:isEncrypted:false:$alice:$record:$value');

      String copyOf(String record) => 'cached:$alice:$record';

      /// The copy of [record] as it is held, or null when there is none.
      Future<AtData?> held(String record) async =>
          await keyValueStore.exists(copyOf(record))
              ? await keyValueStore.get(copyOf(record))
              : null;

      Future<bool> recorded(String id) => notificationManager.isKeyExists(id);

      /// Expects the copy of [record] to hold [value] as bob's atServer sent
      /// it at [updatedAt].
      Future<void> expectCopy(
          String record, String value, String updatedAt) async {
        final AtData? copy = await held(record);
        expect(copy?.data, value);
        expect(copy?.metaData?.ttr, -1);
        expect(copy?.metaData?.isCascade, isTrue);
        expect(copy?.metaData?.updatedAt, DateTime.parse(updatedAt));
      }

      test(
          'A notification of a record whose name begins with "public" changes'
          ' its cached copy', () async {
        for (final String name in ['publicity', 'public', 'publickey']) {
          final String record = '$name.wavi$bob';
          expect(await update('$name-1', record, 'v1', t1), 'data:success');
          await expectCopy(record, 'v1', t1);
          expect((await held(record))?.metaData?.isEncrypted, isFalse);

          expect(
              await deliver('notify:id:$name-2:update:messageType:key:ttr:-1'
                  ':ccd:true:uAt:$t2:isEncrypted:true:$alice:$record:v2'),
              'data:success');
          await expectCopy(record, 'v2', t2);
          expect((await held(record))?.metaData?.isEncrypted, isTrue);
          expect(await recorded('$name-2'), isTrue);
          expect(monitor.pushed.last.id, '$name-2');
          expect(monitor.pushed.last.notification, '$alice:$record');
        }
      });

      test(
          'A notification of a public record changes its cached copy', () async {
        const String copy = 'cached:public:phone.wavi@bob';
        for (final (String id, String value) in [
          ('n1', 'v1'),
          ('n2', 'v2')
        ]) {
          expect(
              await deliver('notify:id:$id:update:messageType:key:ttr:-1'
                  ':isEncrypted:true:$alice:public:$phone:$value'),
              'data:success');
          final AtData? copied = await keyValueStore.get(copy);
          expect(copied?.data, value);
          expect(copied?.metaData?.isEncrypted, isFalse);
          expect(await recorded(id), isTrue);
        }
        expect(await (await keyValueStore.getKeys(regex: 'cached:')).toList(),
            [copy]);
      });

      test(
          "A client's notification of a record whose name begins with"
          ' "public" is queued with its recipient', () async {
        // NOTE delivery waits here, so the notification stays queued.
        when(() => mockSecondaryAddressFinder.findSecondary(bob))
            .thenAnswer((_) => Completer<at_lookup.SecondaryAddress>().future);
        for (final (String id, String said, bool isEncrypted) in [
          ('n1', ':isEncrypted:true', true),
          ('n2', ':isEncrypted:false', false),
          ('n3', '', true),
        ]) {
          expect(
              await send(
                  handler,
                  'notify:id:$id:update:messageType:key:ttr:-1$said'
                  ':$bob:publicity.wavi$alice:v1',
                  aliceClient()),
              'data:$id');
          final AtNotification? queued = await notifStore.get(id);
          expect(queued?.notification, '$bob:publicity.wavi$alice');
          expect(queued?.toAtSign, bob);
          expect(queued?.type, NotificationType.sent);
          expect(queued?.atMetadata?.isEncrypted, isEncrypted);
          expect(
              notificationManager.prepareNotifyCommandBody(queued!),
              endsWith(':isEncrypted:$isEncrypted'
                  ':$bob:publicity.wavi$alice:v1'));
        }
      });
    });
  }
}
