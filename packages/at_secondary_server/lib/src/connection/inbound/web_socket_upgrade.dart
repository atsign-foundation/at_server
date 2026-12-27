import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const String _acceptGuid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

/// Answers [request] with `101 Switching Protocols` and returns a
/// server-side WebSocket with the socket it runs over. No subprotocol and no
/// extension is negotiated, so a client that offers compression is sent
/// uncompressed frames.
///
/// A request that is not a WebSocket upgrade, or repeats one of its headers,
/// is answered `400`, and the returned future fails with a
/// [WebSocketException].
Future<(WebSocket, FilteredSocket)> upgradeToWebSocket(
    HttpRequest request) async {
  final HttpResponse response = request.response;
  if (!_isUpgradeRequest(request)) {
    response.statusCode = HttpStatus.badRequest;
    response.close().ignore();
    throw const WebSocketException('Invalid WebSocket upgrade request');
  }
  final String key = request.headers.value('Sec-WebSocket-Key')!;
  response
    ..statusCode = HttpStatus.switchingProtocols
    ..headers.add(HttpHeaders.connectionHeader, 'Upgrade')
    ..headers.add(HttpHeaders.upgradeHeader, 'websocket')
    ..headers.add('Sec-WebSocket-Accept',
        base64.encode(sha1.convert(latin1.encode('$key$_acceptGuid')).bytes))
    ..headers.contentLength = 0;
  final FilteredSocket socket = FilteredSocket(await response.detachSocket());
  return (WebSocket.fromUpgradedSocket(socket, serverSide: true), socket);
}

/// Whether [request] is a WebSocket upgrade with each of its headers once.
bool _isUpgradeRequest(HttpRequest request) {
  try {
    return WebSocketTransformer.isUpgradeRequest(request);
  } on HttpException {
    return false;
  }
}

/// A socket that passes on a chunk it reads only when [admits] allows it, and
/// drops it otherwise.
class FilteredSocket extends StreamView<Uint8List> implements Socket {
  FilteredSocket(this._socket) : super(_socket);

  final Socket _socket;

  /// Whether to pass on the next chunk read, of this many bytes. Until this
  /// is set, every chunk is dropped.
  bool Function(int length) admits = (_) => false;

  @override
  StreamSubscription<Uint8List> listen(void Function(Uint8List event)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _socket.where((Uint8List chunk) => admits(chunk.length)).listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  Encoding get encoding => _socket.encoding;

  @override
  set encoding(Encoding value) => _socket.encoding = value;

  @override
  void add(List<int> data) => _socket.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _socket.addError(error, stackTrace);

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) =>
      _socket.addStream(stream);

  @override
  void write(Object? object) => _socket.write(object);

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) =>
      _socket.writeAll(objects, separator);

  @override
  void writeCharCode(int charCode) => _socket.writeCharCode(charCode);

  @override
  void writeln([Object? object = '']) => _socket.writeln(object);

  @override
  Future<dynamic> flush() => _socket.flush();

  @override
  Future<dynamic> close() => _socket.close();

  @override
  Future<dynamic> get done => _socket.done;

  @override
  void destroy() => _socket.destroy();

  @override
  InternetAddress get address => _socket.address;

  @override
  int get port => _socket.port;

  @override
  InternetAddress get remoteAddress => _socket.remoteAddress;

  @override
  int get remotePort => _socket.remotePort;

  @override
  bool setOption(SocketOption option, bool enabled) =>
      _socket.setOption(option, enabled);

  @override
  Uint8List getRawOption(RawSocketOption option) =>
      _socket.getRawOption(option);

  @override
  void setRawOption(RawSocketOption option) => _socket.setRawOption(option);
}
