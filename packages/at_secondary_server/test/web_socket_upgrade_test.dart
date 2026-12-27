import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:at_commons/at_commons.dart' show ConnectionInvalidException;
import 'package:at_secondary/src/connection/inbound/inbound_connection_manager.dart';
import 'package:at_secondary/src/connection/inbound/inbound_web_socket_connection.dart';
import 'package:at_secondary/src/connection/inbound/web_socket_upgrade.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart'
    show logger;
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/server/http_request_handler.dart';
import 'package:at_secondary/src/server/server_context.dart';
import 'package:at_server_spec/at_server_spec.dart'
    show AuthType, InboundConnection;
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart' show Fake;
import 'package:test/test.dart';

import 'test_utils.dart';

/// Catalogue: features/connections/unsent_bytes_bound.feature
void main() {
  const int limit = 64 * 1024;
  const List<int> ping = <int>[0x89, 0x80, 1, 2, 3, 4];
  final List<HttpServer> servers = <HttpServer>[];
  final List<Socket> clients = <Socket>[];
  AtSecondaryContext? priorContext;

  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp();
    priorContext = AtSecondaryServerImpl.getInstance().serverContext;
    AtSecondaryServerImpl.getInstance().serverContext = AtSecondaryContext()
      ..inboundMaxUnsentBytes = limit;
    atServer.inboundConnectionManager =
        InboundConnectionManager(serverAtSign: alice, poolSize: 10);
  });

  tearDown(() async {
    for (final Socket client in clients) {
      client.destroy();
    }
    clients.clear();
    for (final InboundConnection c
        in atServer.inboundConnectionManager.pool.getConnections().toList()) {
      await c.close();
    }
    for (final HttpServer server in servers) {
      await server.close(force: true);
    }
    servers.clear();
    AtSecondaryServerImpl.getInstance().serverContext = priorContext;
    await verbTestsTearDown();
  });

  /// A raw client of a WebSocket upgraded by
  /// [AtSecondaryServerImpl.routeHttpRequest], once it has read the 101 and
  /// the frame carrying the `@` prompt; [extraHeaders] go in the upgrade
  /// request.
  Future<_Client> connect({String extraHeaders = ''}) async {
    final HttpServer http =
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    servers.add(http);
    final AtServerHttpRequestHandler handler =
        AtServerHttpRequestHandler(alice, keyValueStore, enMgr);
    http.listen((HttpRequest r) => atServer.routeHttpRequest(r, handler));
    final Socket socket =
        await Socket.connect(InternetAddress.loopbackIPv4, http.port);
    clients.add(socket);
    final _Client client = _Client(socket);
    socket.write('GET /ws HTTP/1.1\r\n'
        'Host: 127.0.0.1:${http.port}\r\n'
        'Upgrade: websocket\r\n'
        'Connection: Upgrade\r\n'
        'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
        'Sec-WebSocket-Version: 13\r\n'
        '$extraHeaders\r\n');
    final Stopwatch waited = Stopwatch()..start();
    while (client.firstFrame.length < 3 && waited.elapsed.inSeconds < 3) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(client.firstFrame, hasLength(greaterThanOrEqualTo(3)),
        reason: 'precondition: the upgrade answered and the prompt arrived');
    return client;
  }

  InboundWebSocketConnection serverSide() =>
      atServer.inboundConnectionManager.pool.getConnections().single
          as InboundWebSocketConnection;

  group('Given a WebSocket monitor connection whose client has stopped reading',
      () {
    test(
        'when more than the limit is waiting, then the atServer destroys its socket at once and logs one warning',
        () async {
      final _Client client = await connect();
      client.subscription.pause();
      final InboundWebSocketConnection server = serverSide();
      server.metaData
        ..isAuthenticated = true
        ..authType = AuthType.apkam
        ..enrollmentId = 'e1';
      server.isMonitor = true;
      final Level priorLevel = server.logger.logger.level;
      server.logger.level = 'warning';
      final List<String> warnings = <String>[];
      final StreamSubscription<LogRecord> logs = server.logger.logger.onRecord
          .where((LogRecord r) => r.level == Level.WARNING)
          .listen((LogRecord r) => warnings.add(r.message));
      addTearDown(() async {
        await logs.cancel();
        server.logger.logger.level = priorLevel;
      });

      Object? refused;
      for (int i = 0; refused == null && i < 4000; i++) {
        try {
          await server.write('notification: {"id":"n$i",'
              '"value":"${'v' * 8192}"}\n');
        } on ConnectionInvalidException catch (e) {
          refused = e;
        }
        await Future<void>.delayed(Duration.zero);
      }
      expect(refused, isNotNull,
          reason: 'precondition: the limit closed the connection');

      Object? outcome;
      unawaited(client.socket.done.then(
          (_) => outcome ??= 'ended without an error',
          onError: (Object e) => outcome ??= e));
      for (int i = 0; outcome == null && i < 60; i++) {
        client.socket.add(ping);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      expect(outcome, isA<SocketException>(),
          reason: 'a client that never read finds the atServer end of its '
              'connection gone when it next sends');
      expect(server.metaData.isClosed, isTrue);
      expect(
          warnings.single,
          allOf(
              contains('session ${server.metaData.sessionID} '
                  '(apkam, enrollment e1)'),
              contains('bytes would be waiting'),
              contains('over the limit of $limit')));
    });
  });

  group('Given a WebSocket connection that has been written to', () {
    test(
        'when the client sends a close frame and closes its socket, then the atServer closes the connection and its socket, and the connection leaves the pool',
        () async {
      final _Client client = await connect();
      final InboundWebSocketConnection server = serverSide();

      client.socket.add(<int>[0x88, 0x82, 1, 2, 3, 4, 0x03 ^ 1, 0xe8 ^ 2]);
      unawaited(client.socket.close());
      await client.ended.future.timeout(const Duration(seconds: 3),
          onTimeout: () => fail('the atServer did not close its socket'));
      final Stopwatch waited = Stopwatch()..start();
      while (atServer.inboundConnectionManager.pool.getCurrentSize() > 0 &&
          waited.elapsed.inSeconds < 3) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(server.metaData.isClosed, isTrue);
      expect(atServer.inboundConnectionManager.pool.getCurrentSize(), 0);
    });
  });

  group('Given an upgrade request that repeats its Sec-WebSocket-Key', () {
    test('when it is sent, then it is answered 400', () async {
      final HttpServer http =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      servers.add(http);
      final AtServerHttpRequestHandler handler =
          AtServerHttpRequestHandler(alice, keyValueStore, enMgr);
      http.listen((HttpRequest r) => atServer.routeHttpRequest(r, handler));
      final Socket socket =
          await Socket.connect(InternetAddress.loopbackIPv4, http.port);
      clients.add(socket);
      final _Client client = _Client(socket);

      socket.write('GET /ws HTTP/1.1\r\n'
          'Host: 127.0.0.1:${http.port}\r\n'
          'Upgrade: websocket\r\n'
          'Connection: Upgrade\r\n'
          'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
          'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
          'Sec-WebSocket-Version: 13\r\n\r\n');
      final Stopwatch waited = Stopwatch()..start();
      while (client._headersEnd < 0 && waited.elapsed.inSeconds < 3) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(client.headers, startsWith('HTTP/1.1 400'),
          reason: 'the request is answered, and refused');
    });
  });

  group('Given a client that offers compression and a subprotocol', () {
    test('when it upgrades, then it gets neither and its frames are sent whole',
        () async {
      final _Client client = await connect(
          extraHeaders: 'Sec-WebSocket-Extensions: permessage-deflate;'
              ' client_max_window_bits\r\n'
              'Sec-WebSocket-Protocol: atProtocol\r\n');

      final String headers = client.headers.toLowerCase();
      expect(headers, startsWith('http/1.1 101'));
      expect(headers, isNot(contains('sec-websocket-extensions')));
      expect(headers, isNot(contains('sec-websocket-protocol')));
      expect(client.firstFrame.sublist(0, 3), [0x81, 0x01, 0x40],
          reason: 'one text frame carrying @, with no compression bit');
    });
  });

  group('Given a filtered socket', () {
    test(
        'when a chunk arrives before it is told what to admit, then the chunk is dropped and a later one is passed on',
        () async {
      final StreamController<Uint8List> chunks = StreamController<Uint8List>();
      final FilteredSocket filtered =
          FilteredSocket(_ChunkSocket(chunks.stream));
      final StreamIterator<Uint8List> passedOn =
          StreamIterator<Uint8List>(filtered);
      final Future<bool> next = passedOn.moveNext();
      chunks.add(utf8.encode('first'));
      await pumpEventQueue();

      filtered.admits = (_) => true;
      chunks.add(utf8.encode('second'));

      expect(await next, isTrue);
      expect(utf8.decode(passedOn.current), 'second');
      await passedOn.cancel();
    });

    test(
        'when it is read as a broadcast stream, then only what it admits is passed on',
        () async {
      final StreamController<Uint8List> chunks = StreamController<Uint8List>();
      final FilteredSocket filtered =
          FilteredSocket(_ChunkSocket(chunks.stream))
            ..admits = (int length) => length < 5;
      final List<String> passedOn = <String>[];
      filtered
          .asBroadcastStream()
          .listen((Uint8List chunk) => passedOn.add(utf8.decode(chunk)));

      chunks
        ..add(utf8.encode('first'))
        ..add(utf8.encode('next'));
      await pumpEventQueue();

      expect(passedOn, ['next']);
    });
  });

  group('Given a WebSocket connection that has not logged in', () {
    late StreamController<Uint8List> chunks;
    late _ChunkSocket socket;
    late InboundWebSocketConnection connection;
    late List<String> taken;
    late List<LogRecord> refusals;

    setUp(() {
      chunks = StreamController<Uint8List>();
      socket = _ChunkSocket(chunks.stream);
      final FilteredSocket filtered = FilteredSocket(socket);
      connection = InboundWebSocketConnection(
          WebSocket.fromUpgradedSocket(filtered, serverSide: true),
          filtered,
          'chunks',
          null);
      taken = <String>[];
      connection.acceptRequests(
          (String command, InboundConnection _) async => taken.add(command));
      addTearDown(chunks.close);

      final Level priorLevel = logger.logger.level;
      logger.level = 'finest';
      refusals = <LogRecord>[];
      final StreamSubscription<LogRecord> logs =
          logger.logger.onRecord.listen(refusals.add);
      addTearDown(() async {
        await logs.cancel();
        logger.logger.level = priorLevel;
      });
    });

    test(
        'when a message over the limit ends in the same read as a further message, then it is refused once and nothing is dispatched',
        () async {
      final List<int> overLimit = _message('pkam:${'a' * 65532}');
      chunks.add(Uint8List.fromList(
          <int>[..._message(''), ...overLimit.sublist(0, 40000)]));
      await pumpEventQueue();
      expect(refusals, isEmpty, reason: 'precondition: nothing refused yet');

      chunks.add(Uint8List.fromList(
          <int>[...overLimit.sublist(40000), ..._message('info:brief\n')]));
      await pumpEventQueue();

      expect(refusals.single.level, Level.INFO);
      expect(refusals.single.message,
          endsWith('A command is at most 65536 bytes before login'));
      expect(taken, isEmpty);
      expect('error:'.allMatches(socket.written), hasLength(1));
      expect(connection.metaData.isClosed, isTrue);

      chunks.add(Uint8List(65537));
      await pumpEventQueue();

      expect(refusals, hasLength(1),
          reason: 'what arrives after the refusal is not refused again');
    });

    test(
        'when it was closed for an invalid verb and more than the limit then arrives, then nothing more is logged or written',
        () async {
      chunks.add(_message('foo:bar\n'));
      await pumpEventQueue();
      expect(refusals.single.message, contains('invalid verb'),
          reason: 'precondition: refused for its verb');
      expect(connection.metaData.isClosed, isTrue, reason: 'precondition');
      final String written = socket.written;

      chunks.add(Uint8List(65537));
      await pumpEventQueue();

      expect(refusals, hasLength(1));
      expect(socket.written, written);
    });

    test(
        "when the client's TCP connection ends with no close frame, then the connection closes",
        () async {
      await chunks.close();
      await pumpEventQueue();

      expect(connection.metaData.isClosed, isTrue);
    });

    test(
        'when reading its socket fails, then the connection closes and no error is left unhandled',
        () async {
      chunks.addError(const SocketException('connection reset'));
      await pumpEventQueue();

      expect(connection.metaData.isClosed, isTrue);
    });
  });
}

/// A WebSocket text frame carrying the whole of [text].
Uint8List _message(String text) {
  final List<int> payload = utf8.encode(text);
  // NOTE a mask of zeros leaves the payload as it is.
  return (BytesBuilder()
        ..add(<int>[0x81, 0xff])
        ..add((ByteData(8)..setUint64(0, payload.length)).buffer.asUint8List())
        ..add(<int>[0, 0, 0, 0])
        ..add(payload))
      .takeBytes();
}

/// A socket that reads the chunks of a stream, and keeps what is written to
/// it.
class _ChunkSocket extends StreamView<Uint8List> with Fake implements Socket {
  _ChunkSocket(super.chunks);

  final List<int> _written = <int>[];

  /// Everything written to this socket, one character for each byte.
  String get written => latin1.decode(_written);

  @override
  InternetAddress get remoteAddress => InternetAddress.loopbackIPv4;

  @override
  int get remotePort => 9999;

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) =>
      stream.forEach(_written.addAll);

  @override
  Future<dynamic> close() async {}
}

/// A raw socket that upgraded to a WebSocket, and what it has read.
class _Client {
  _Client(this.socket) {
    subscription =
        socket.listen(_read.addAll, onError: (Object _) {}, onDone: () {
      if (!ended.isCompleted) {
        ended.complete();
      }
    });
  }

  final Socket socket;
  final List<int> _read = <int>[];
  final Completer<void> ended = Completer<void>();
  late final StreamSubscription<Uint8List> subscription;

  int get _headersEnd =>
      latin1.decode(_read, allowInvalid: true).indexOf('\r\n\r\n');

  /// The upgrade response's status line and headers.
  String get headers {
    final int end = _headersEnd;
    return end < 0 ? '' : latin1.decode(_read.sublist(0, end));
  }

  /// The bytes read after the upgrade response.
  List<int> get firstFrame {
    final int end = _headersEnd;
    return end < 0 ? const <int>[] : _read.sublist(end + 4);
  }
}
