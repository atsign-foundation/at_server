import 'dart:async';
import 'dart:io';

import 'package:at_secondary/src/connection/inbound/web_socket_upgrade.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/server/http_connections.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

class _FakeSecureSocket extends Fake implements SecureSocket {
  bool destroyed = false;

  @override
  String? get selectedProtocol => null;

  @override
  X509Certificate? get peerCertificate => null;

  @override
  void destroy() => destroyed = true;
}

class _FakeWebSocket extends Fake implements WebSocket {
  bool closed = false;

  @override
  Future close([int? code, String? reason]) async => closed = true;
}

class _FakeHttpConnections extends Fake implements HttpConnections {}

class _FakeSocket extends Fake implements Socket {}

void main() {
  late MockInboundConnectionManager manager;

  setUpAll(() {
    verbTestsSetUpLogging();
    registerFallbackValue(_FakeSecureSocket());
    registerFallbackValue(_FakeWebSocket());
    registerFallbackValue(FilteredSocket(_FakeSocket()));
    registerFallbackValue((String _, InboundConnection __) {});
    registerFallbackValue((List<int> _, InboundConnection __) {});
  });

  setUp(() {
    manager = MockInboundConnectionManager();
    AtSecondaryServerImpl.getInstance().inboundConnectionManager = manager;
  });

  /// Starts [accept] the way a listener does, without awaiting it, and
  /// returns every error that escaped to the zone it ran in.
  Future<List<Object>> uncaughtFrom(Future<void> Function() accept) async {
    final List<Object> uncaught = [];
    runZonedGuarded(() => unawaited(accept()), (e, _) => uncaught.add(e));
    await Future.delayed(const Duration(milliseconds: 100));
    return uncaught;
  }

  test('an unexpected error accepting a socket closes only that socket',
      () async {
    when(() => manager.createSocketConnection(any(),
        sessionId: any(named: 'sessionId'))).thenThrow(StateError('injected'));
    final socket = _FakeSecureSocket();

    final uncaught = await uncaughtFrom(() =>
        AtSecondaryServerImpl.getInstance()
            .acceptSocket(socket, _FakeHttpConnections()));

    expect(uncaught, isEmpty);
    expect(socket.destroyed, isTrue);
  });

  test(
      'an unexpected error once the connection is pooled closes the connection',
      () async {
    final MockInboundConnection connection = MockInboundConnection();
    when(() => connection.acceptRequests(any()))
        .thenThrow(StateError('injected'));
    when(() => connection.close()).thenAnswer((_) async {});
    when(() => manager.createSocketConnection(any(),
        sessionId: any(named: 'sessionId'))).thenReturn(connection);
    final socket = _FakeSecureSocket();

    final uncaught = await uncaughtFrom(() =>
        AtSecondaryServerImpl.getInstance()
            .acceptSocket(socket, _FakeHttpConnections()));

    expect(uncaught, isEmpty);
    verify(() => connection.close()).called(1);
  });

  test('an unexpected error setting up a WebSocket closes only that WebSocket',
      () async {
    when(() => manager.createWebSocketConnection(any(), any(),
        sessionId: any(named: 'sessionId'))).thenThrow(StateError('injected'));
    final ws = _FakeWebSocket();

    final uncaught = await uncaughtFrom(() =>
        AtSecondaryServerImpl.getInstance()
            .webSocketListener(ws, FilteredSocket(_FakeSocket())));

    expect(uncaught, isEmpty);
    expect(ws.closed, isTrue);
  });
}
