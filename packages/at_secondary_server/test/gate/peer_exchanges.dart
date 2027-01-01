import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/delete_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_fetch_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_list_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_status_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/proxy_lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/scan_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:test/test.dart';

import '../test_utils.dart';

final Atsign carol = '@carol'.toAtsign();
final Atsign chuck = '@chuck'.toAtsign();
final Atsign dave = '@dave'.toAtsign();

/// The gate of the atServer under test.
Gatekeeper get gate => AtSecondaryServerImpl.getInstance().gatekeeper;

/// A connection that records whether it was closed.
class RecordingConnection extends DummyInboundConnection {
  bool closed = false;

  /// A connection on which pol has proved [other].
  RecordingConnection.ofPeer(Atsign other) {
    metadata
      ..isPolAuthenticated = true
      ..from = true
      ..fromAtSign = other;
  }

  /// A connection of one of this atSign's own clients.
  RecordingConnection.ofOwnClient() {
    metadata
      ..isAuthenticated = true
      ..self = true
      ..authType = AuthType.cram;
  }

  @override
  Future<void> close() async => closed = true;
}

AbstractVerbHandler _handlerOf(String command) {
  if (command.startsWith('notify:list')) {
    return NotifyListVerbHandler(keyValueStore, notificationManager);
  }
  if (command.startsWith('notify:fetch')) {
    return NotifyFetchVerbHandler(keyValueStore, notificationManager);
  }
  if (command.startsWith('notify:status')) {
    return NotifyStatusVerbHandler(keyValueStore, notificationManager);
  }
  if (command.startsWith('notify:')) {
    return NotifyVerbHandler(keyValueStore, notificationManager);
  }
  if (command.startsWith('scan')) {
    return ScanVerbHandler(
        keyValueStore, mockOutboundClientManager, cacheManager);
  }
  if (command.startsWith('update:')) {
    return UpdateVerbHandler(
        keyValueStore, statsNotificationService, notificationManager, alice);
  }
  if (command.startsWith('delete:')) {
    return DeleteVerbHandler(
        keyValueStore, statsNotificationService, notificationManager);
  }
  if (command.startsWith('plookup:')) {
    return ProxyLookupVerbHandler(
        keyValueStore, mockOutboundClientManager, cacheManager,
        accessLog: atAccessLog);
  }
  return LookupVerbHandler(
      keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
      accessLog: atAccessLog);
}

/// What [command] is answered with on [connection].
Future<String?> answerOn(
        RecordingConnection connection, String command) async =>
    (await _handlerOf(command).processInternal(command, connection)).data;

/// What [other]'s atServer is answered with when it sends [command].
Future<String?> answerTo(Atsign other, String command) =>
    answerOn(RecordingConnection.ofPeer(other), command);

/// What one of this atSign's own clients is answered when it sends [command].
Future<String?> answerToClient(String command) =>
    answerOn(RecordingConnection.ofOwnClient(), command);

/// The error code one of this atSign's own clients is refused with when it
/// sends [command].
Future<String?> refusalToClient(String command) =>
    refusalOn(RecordingConnection.ofOwnClient(), command);

/// The error code [command] is refused with on [connection].
Future<String?> refusalOn(
    RecordingConnection connection, String command) async {
  final String? answer;
  try {
    answer = await answerOn(connection, command);
  } on Exception catch (e) {
    return GlobalExceptionHandler.getInstance().getErrorCode(e);
  }
  fail('"$command" was answered $answer, not refused');
}

/// The error code [other]'s atServer is refused with when it sends [command].
Future<String?> refusalTo(Atsign other, String command) =>
    refusalOn(RecordingConnection.ofPeer(other), command);

/// Sends [command] on [connection] as its listener does, and returns what was
/// written back.
Future<String?> writtenOn(
    RecordingConnection connection, String command) async {
  try {
    await _handlerOf(command).process(command, connection);
  } on Exception catch (e) {
    await GlobalExceptionHandler.getInstance()
        .handle(e, atConnection: connection);
  }
  return connection.lastWrittenData;
}
