import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:at_commons/at_commons.dart';
import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_manager.dart';
import 'package:at_secondary/src/server/http_connections.dart';
import 'package:at_secondary/src/verb/executor/default_verb_executor.dart';
import 'package:at_secondary/src/verb/handler/otp_verb_handler.dart';
import 'package:at_secondary/src/verb/manager/verb_handler_manager.dart';
import 'package:at_server_spec/at_server_spec.dart' show InboundConnection;
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

const String _certs =
    '../../tools/build_virtual_environment/ve_base/contents/atsign/secondary/base/certs';

void main() {
  late SecureServerSocket serverSocket;
  late HttpConnections http;
  final List<_Client> clients = <_Client>[];

  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async {
    await verbTestsSetUp();
    final MockSecondaryAddressFinder atDirectory = MockSecondaryAddressFinder();
    // NOTE the host is the name in the client certificate @bob's atServer
    // presents; nothing connects to it.
    when(() => atDirectory.findSecondary(bob)).thenAnswer((_) async =>
        at_lookup.SecondaryAddress('vip.ve.atsign.zone', bobPort));
    atServer.inboundConnectionManager =
        InboundConnectionManager(serverAtSign: alice, poolSize: 10);
    atServer.verbHandlerManager = DefaultVerbHandlerManager(
      keyValueStore,
      mockOutboundClientManager,
      cacheManager,
      statsNotificationService,
      notificationManager,
      enMgr,
      alice,
      commitLog: atCommitLog,
      accessLog: atAccessLog,
      secondaryAddressFinder: atDirectory,
    );
    atServer.executor = DefaultVerbExecutor();
    atServer.resume();
    serverSocket = await SecureServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChain('$_certs/fullchain.pem')
          ..usePrivateKey('$_certs/privkey.pem')
          ..setTrustedCertificates('$_certs/cacert.pem')
          ..setAlpnProtocols(['atProtocol/1.0', 'http/1.1'], true),
        requestClientCertificate: true);
    http = atServer.listenOn(serverSocket, httpMaxLimit: 10);
  });

  tearDown(() async {
    for (final _Client client in clients) {
      client.socket.destroy();
    }
    clients.clear();
    for (final InboundConnection c
        in atServer.inboundConnectionManager.pool.getConnections().toList()) {
      await c.close();
    }
    await http.close();
    await serverSocket.close();
    await verbTestsTearDown();
  });

  /// A new connection to @alice's atServer, past its first prompt, presenting
  /// the client certificate of [context] when given.
  Future<_Client> connect({SecurityContext? context}) async {
    final _Client client = _Client(await SecureSocket.connect(
        InternetAddress.loopbackIPv4, serverSocket.port,
        context: context,
        supportedProtocols: ['atProtocol/1.0'],
        onBadCertificate: (_) => true));
    clients.add(client);
    await client.until(() => client.received == '@', 'the first prompt');
    client.consume();
    return client;
  }

  /// A connection on which @alice's client has logged in with pkam:.
  Future<_Client> aliceClient() async {
    await keyValueStore.put(AtConstants.atPkamPublicKey,
        AtData()..data = bobServerSigningKeypair.publicKey.toString());
    final _Client client = await connect();
    client.send('from:$alice\n');
    final String challenge =
        (await client.answer()).substring('data:'.length);
    final String signature = base64Encode(bobServerSigningKeypair.privateKey
        .createSHA256Signature(utf8.encode(challenge)));
    client.send('pkam:$signature\n');
    expect(await client.answer(), 'data:success',
        reason: 'precondition: logged in');
    return client;
  }

  /// A connection on which @bob's atServer has completed pol.
  Future<_Client> bobAtServer() async {
    final _Client peer = await connect(
        context: SecurityContext()
          ..useCertificateChain('$_certs/mtls/fullchain.pem')
          ..usePrivateKey('$_certs/mtls/privkey.pem'));
    peer.send('from:$bob\n');
    final String proof = await peer.answer();
    expect(proof, startsWith('data:proof:'), reason: 'precondition: from:');
    final List<String> parts = proof.substring('data:proof:'.length).split(':');
    final String sessionName = parts.first;
    final String signed = base64Encode(bobServerSigningKeypair.privateKey
        .createSHA256Signature(utf8.encode(parts.last)));
    when(() => mockOutboundConnection.write('lookup:$sessionName\n'))
        .thenAnswer((_) async {
      socketOnDataFn('data:$signed\n@'.codeUnits);
    });
    when(() => mockOutboundConnection.write('lookup:signing_publickey$bob\n'))
        .thenAnswer((_) async {
      socketOnDataFn(
          'data:${bobServerSigningKeypair.publicKey}\n@'.codeUnits);
    });
    peer.send('pol\n');
    await peer.until(
        () => peer.unread.endsWith('$bob@'), 'precondition: pol answered');
    peer.consume();
    return peer;
  }

  group('A command over 65,536 bytes is refused before login', () {
    test('A command over 65,536 bytes is refused before login', () async {
      final _Client client = await connect();

      client.send('pkam:${'a' * (65537 - 'pkam:'.length)}');

      expect(await client.answer(), startsWith('error:AT0005'));
      await client.closed;
    });

    test(
        'A command over 65,536 bytes is refused before login: a line of 65,536 '
        'bytes, its line end included, is read', () async {
      final _Client client = await connect();
      final String line =
          'info:brief${' ' * (65535 - 'info:brief'.length)}\n';
      expect(line.length, 65536, reason: 'precondition');

      client.send(line);

      expect(await client.answer(), startsWith('data:'));
      client.send('info:brief\n');
      expect(await client.answer(), startsWith('data:'),
          reason: 'the connection stays open');
    });

    test(
        'A command over 65,536 bytes is refused before login: a line of 65,537 '
        'bytes, its line end included', () async {
      final _Client client = await connect();

      client.send('info:brief${' ' * (65536 - 'info:brief'.length)}\n');

      expect(await client.answer(), startsWith('error:AT0005'));
      await client.closed;
    });
  });

  test(
      'A post-quantum enroll:request with 200 namespaces is accepted before login',
      () async {
    final Map<String, String> namespaces = {
      for (int i = 0; i < 200; i++) 'n${'$i'.padLeft(63, '0')}': 'rw'
    };
    await OtpVerbHandler(keyValueStore).savePasscode('123ABC',
        ttl: 60000, isSpp: false, namespaces: namespaces);
    String enrollRequest(String keyPackage) => 'enroll:request:${jsonEncode({
          'appName': 'a' * 64,
          'deviceName': 'd' * 64,
          'namespaces': namespaces,
          'otp': '123ABC',
          'apkamPublicKey': 'k' * 2604,
          'signingAlgo': 'mldsa65',
          'metadata': {'keyPackage': keyPackage},
        })}\n';
    final String command =
        enrollRequest('p' * (27638 - enrollRequest('').length));
    expect(command.length, 27638, reason: 'precondition');
    final _Client client = await connect();

    client.send(command);

    final String answer = await client.answer();
    expect(answer, startsWith('data:'));
    expect(jsonDecode(answer.substring('data:'.length)),
        containsPair('enrollmentId', isNotEmpty));
  });

  test('A long command may follow the answer to a login', () async {
    final _Client client = await aliceClient();
    final String value = 'v' * 1000000;

    client.send('update:phone.wavi$alice $value\n');

    expect(await client.answer(), matches(RegExp(r'^data:\d+$')));
    expect((await keyValueStore.get('phone.wavi$alice'))!.data, value);
  });

  test('Another atServer may send a long command once it has completed pol',
      () async {
    final _Client peer = await bobAtServer();

    peer.send('notify:$alice:phone.wavi$bob:${'v' * 1000000}\n');

    expect(await peer.answer(), 'data:success');
  });
}

/// A client's end of a connection to the atServer.
class _Client {
  _Client(this.socket) {
    socket.listen(_bytes.add, onError: (Object _) => _end(), onDone: _end);
    socket.done.then((_) {}, onError: (Object _) {});
  }

  final SecureSocket socket;
  final BytesBuilder _bytes = BytesBuilder(copy: true);
  final Completer<void> _ended = Completer<void>();
  int _consumed = 0;

  String get received => utf8.decode(_bytes.toBytes());

  /// What has arrived since the last answer was taken.
  String get unread => received.substring(_consumed);

  bool get isClosed => _ended.isCompleted;

  /// Completes once the atServer has closed the connection.
  Future<void> get closed => _ended.future.timeout(const Duration(seconds: 5),
      onTimeout: () => fail('the atServer did not close the connection'));

  void send(String text) => socket.add(utf8.encode(text));

  void consume() => _consumed = received.length;

  /// The next line the atServer writes, without the prompt before it.
  Future<String> answer() async {
    await until(() => unread.contains('\n'), 'an answer');
    final String line = unread.substring(0, unread.indexOf('\n'));
    _consumed += line.length + 1;
    return line.substring(line.indexOf(RegExp('data:|error:')));
  }

  Future<void> until(bool Function() condition, String awaited) async {
    for (int i = 0; i < 2000 && !condition() && !isClosed; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(condition(), isTrue,
        reason: 'waiting for $awaited, received'
            ' "${unread.length > 300 ? unread.substring(0, 300) : unread}"'
            '${isClosed ? ', then the connection closed' : ''}');
  }

  void _end() {
    if (!_ended.isCompleted) _ended.complete();
  }
}
