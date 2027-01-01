// The at-rest forms of the refused status, on both backends. These are frozen
// formats: an older atServer reads them, so each is pinned as a raw literal.

// ignore_for_file: implementation_imports
import 'dart:convert';
import 'dart:typed_data';

import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_persistence_secondary_server/hive.dart';
import 'package:at_persistence_secondary_server/src/impl/sqlite/sqlite_notification_codec.dart';
import 'package:hive/src/binary/binary_reader_impl.dart';
import 'package:hive/src/binary/binary_writer_impl.dart';
import 'package:hive/src/hive_impl.dart';
import 'package:test/test.dart';

void main() {
  AtNotification refused() => (AtNotificationBuilder()
        ..id = 'n1'
        ..fromAtSign = '@chuck'
        ..toAtSign = '@alice'
        ..notification = '@alice:inv1.invitations.chat@chuck'
        ..notificationStatus = NotificationStatus.refused
        ..notificationDateTime = DateTime.utc(2026, 10, 11, 9, 30)
        ..expiresAt = DateTime.utc(2026, 10, 11, 9, 45))
      .build();

  NotificationStatus? hiveStatus(List<int> bytes) => NotificationStatusAdapter()
      .read(BinaryReaderImpl(Uint8List.fromList(bytes), HiveImpl()));

  group('Given the Hive notification adapter', () {
    test('when each status is written, then its byte is the one pinned for it',
        () {
      for (final (NotificationStatus status, int byte) in [
        (NotificationStatus.delivered, 0),
        (NotificationStatus.errored, 1),
        (NotificationStatus.queued, 2),
        (NotificationStatus.expired, 3),
        (NotificationStatus.refused, 4),
      ]) {
        final writer = BinaryWriterImpl(HiveImpl());
        NotificationStatusAdapter().write(writer, status);
        expect(writer.toBytes(), [byte], reason: status.name);
        expect(hiveStatus(writer.toBytes()), status);
      }
    });

    test('when a status byte it does not know is read, then it reads no status',
        () {
      // NOTE an atServer that does not know a status relies on this.
      expect(hiveStatus([5]), isNull);
    });
  });

  group('Given the SQLite notification codec', () {
    test('when a refused notification is encoded, then its status is "refused"',
        () {
      final AtNotification n = refused();
      expect(SqliteNotificationCodec.statusExtract(n), 'refused');
      final String payload = SqliteNotificationCodec.encode(n);
      expect((jsonDecode(payload) as Map)['notificationStatus'], 'refused');
      expect(SqliteNotificationCodec.decode(payload).notificationStatus,
          NotificationStatus.refused);
    });

    test(
        'when a status name it does not know is decoded, then it reads no'
        ' status', () {
      // NOTE an atServer that does not know a status relies on this.
      final Map<String, dynamic> payload =
          jsonDecode(SqliteNotificationCodec.encode(refused()));
      payload['notificationStatus'] = 'unheardof';
      expect(
          SqliteNotificationCodec.decode(jsonEncode(payload))
              .notificationStatus,
          isNull);
    });
  });
}
