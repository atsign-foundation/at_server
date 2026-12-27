import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:at_commons/at_builders.dart';
import 'package:at_commons/at_commons.dart';
import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_manager.dart';
import 'package:at_secondary/src/server/http_connections.dart';
import 'package:at_secondary/src/verb/executor/default_verb_executor.dart';
import 'package:at_secondary/src/verb/handler/notify_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/otp_verb_handler.dart';
import 'package:at_secondary/src/verb/manager/verb_handler_manager.dart';
import 'package:at_server_spec/at_server_spec.dart' show InboundConnection;
import 'package:at_utils/at_logger.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

const String _certs =
    '../../tools/build_virtual_environment/ve_base/contents/atsign/secondary/base/certs';

/// An empty WebSocket ping frame.
const List<int> _pingFrame = <int>[0x89, 0x80, 0, 0, 0, 0];

/// Catalogue: features/connection/command_length_before_login.feature, and
/// the scenarios of features/connection/command_matching.feature that need a
/// connection.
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
    when(() => atDirectory.findSecondary(bob)).thenAnswer(
        (_) async => at_lookup.SecondaryAddress('vip.ve.atsign.zone', bobPort));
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

  /// A new WebSocket connection to @alice's atServer, past its first prompt.
  Future<_Client> connectWebSocket() async {
    final HttpClient httpClient = HttpClient()
      ..connectionFactory = (Uri uri, String? _, int? __) =>
          SecureSocket.startConnect(uri.host, uri.port,
              supportedProtocols: ['http/1.1'], onBadCertificate: (_) => true);
    final HttpClientRequest request = await httpClient.openUrl(
        'GET', Uri.parse('https://127.0.0.1:${serverSocket.port}/ws'));
    request.headers
      ..set('Connection', 'Upgrade')
      ..set('Upgrade', 'websocket')
      ..set('Sec-WebSocket-Key', 'dGhlIHNhbXBsZSBub25jZQ==')
      ..set('Sec-WebSocket-Version', '13');
    final HttpClientResponse response = await request.close();
    expect(response.statusCode, HttpStatus.switchingProtocols,
        reason: 'precondition: upgraded');
    final Socket socket = await response.detachSocket();
    final _Client client = _Client(socket,
        webSocket: WebSocket.fromUpgradedSocket(socket, serverSide: false));
    clients.add(client);
    await client.until(() => client.received == '@', 'the first prompt');
    client.consume();
    return client;
  }

  /// A connection on which @alice's client has logged in with pkam:.
  Future<_Client> aliceClient({bool overWebSocket = false}) async {
    await keyValueStore.put(AtConstants.atPkamPublicKey,
        AtData()..data = bobServerSigningKeypair.publicKey.toString());
    final _Client client =
        overWebSocket ? await connectWebSocket() : await connect();
    client.send('from:$alice\n');
    final String challenge = (await client.answer()).substring('data:'.length);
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
      socketOnDataFn('data:${bobServerSigningKeypair.publicKey}\n@'.codeUnits);
    });
    peer.send('pol\n');
    await peer.until(
        () => peer.unread.endsWith('$bob@'), 'precondition: pol answered');
    peer.consume();
    return peer;
  }

  test('A command over 65,536 bytes is refused before login', () async {
    final _Client client = await connect();

    client.send('pkam:${'a' * (65537 - 'pkam:'.length)}');

    expect(await client.answer(),
        'error:AT0005-Exception: A command is at most 65536 bytes before login');
    await client.closed;
  });

  test(
      'A command over 65,536 bytes is refused before login: a line of 65,536 '
      'bytes, its line end included, is read', () async {
    final _Client client = await connect();
    final String line = 'info:brief${' ' * (65535 - 'info:brief'.length)}\n';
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

  test('A command over 65,536 bytes is refused before login over a WebSocket',
      () async {
    final _Client client = await connectWebSocket();

    client.sendUnfinished('pkam:${'a' * (65537 - 'pkam:'.length)}');

    expect(await client.answer(), startsWith('error:AT0005'));
    await client.closed;
  });

  test(
      'A command over 65,536 bytes is refused before login over a WebSocket: '
      'the messages that began it are counted', () async {
    final _Client client = await connectWebSocket();

    client.send('pkam:${'a' * 40000}');
    client.sendUnfinished('a' * 40000);

    expect(await client.answer(), startsWith('error:AT0005'));
    await client.closed;
  });

  test(
      'A command over 65,536 bytes is refused before login over a WebSocket: '
      'commands already answered are not counted', () async {
    final _Client client = await connectWebSocket();
    final String command =
        'info:brief${' ' * (1000 - 'info:brief\n'.length)}\n';

    for (int sent = 0; sent <= 2 * 65536; sent += command.length) {
      client.ping();
      client.send(command);
      expect(await client.answer(), startsWith('data:'),
          reason: 'after $sent bytes');
    }
  });

  group('Given a WebSocket connection that has not authenticated', () {
    test(
        'when it sends only ping frames, then it is refused once they pass '
        '65,536 bytes', () async {
      final _Client client = await connectWebSocket();
      final _Client control = await connectWebSocket();
      const String command = 'info:brief\n';
      final int underLimit =
          (65536 - webSocketTextFrame(command).length) ~/ _pingFrame.length;
      final int overLimit = 65536 ~/ _pingFrame.length + 1;

      client.ping(underLimit);
      control
        ..ping(underLimit)
        ..send(command);

      expect(await control.answer(), startsWith('data:'),
          reason: 'pings under the limit leave a connection usable');
      expect(client.unread, isEmpty,
          reason: 'nothing is refused under the limit');
      expect(client.isClosed, isFalse,
          reason: 'the connection stays open under the limit');

      client.ping(overLimit - underLimit);

      expect(await client.answer(), startsWith('error:AT0005'));
      await client.closed;
    });
  });

  test('A message sent in the same write as the upgrade request is answered',
      () async {
    final SecureSocket socket = await SecureSocket.connect(
        InternetAddress.loopbackIPv4, serverSocket.port,
        supportedProtocols: ['http/1.1'], onBadCertificate: (_) => true);
    addTearDown(socket.destroy);
    final List<int> received = <int>[];
    final Completer<void> answered = Completer<void>();
    socket.listen((Uint8List chunk) {
      received.addAll(chunk);
      if (!answered.isCompleted && latin1.decode(received).contains('data:{')) {
        answered.complete();
      }
    }, onError: (Object _) {});

    socket.add(<int>[
      ...utf8.encode('GET /ws HTTP/1.1\r\n'
          'Host: 127.0.0.1:${serverSocket.port}\r\n'
          'Upgrade: websocket\r\n'
          'Connection: Upgrade\r\n'
          'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
          'Sec-WebSocket-Version: 13\r\n\r\n'),
      ...webSocketTextFrame('info:brief\n'),
    ]);

    await answered.future.timeout(const Duration(seconds: 5),
        onTimeout: () => fail('no answer; received'
            ' "${latin1.decode(received)}"'));
  });

  test('A command over 10,240,000 bytes is refused after login', () async {
    final _Client client = await aliceClient();
    final String start = 'update:phone.wavi$alice ';

    client.send('$start${'v' * (10240001 - start.length)}');

    expect(
        await client.answer(),
        'error:AT0005-Buffer limit exceeded :'
        ' A command is at most 10240000 bytes');
    await client.closed;
  });

  test(
      'A command over 10,240,000 bytes is refused after login over a WebSocket',
      () async {
    final _Client client = await aliceClient(overWebSocket: true);
    client.send('update:phone.wavi$alice ${'v' * 1000000}\n');
    expect(await client.answer(), matches(RegExp(r'^data:\d+$')),
        reason: 'a command over the limit before login is accepted');

    client.sendUnfinished('update:phone.wavi$alice ${'v' * 10240000}');

    expect(
        await client.answer(),
        'error:AT0005-Buffer limit exceeded :'
        ' A command is at most 10240000 bytes');
    await client.closed;
  });

  test(
      'A post-quantum enroll:request with 200 namespaces is accepted before login',
      () async {
    final String otp = 'S' * 32;
    final Map<String, String> namespaces = {
      for (int i = 0; i < 200; i++) '$i'.padLeft(64, 'n'): 'rw'
    };
    await OtpVerbHandler(keyValueStore)
        .savePasscode(otp, ttl: 60000, isSpp: false, namespaces: namespaces);
    final String command = (EnrollVerbBuilder()
          ..operation = EnrollOperationEnum.request
          ..appName = 'a' * 64
          ..deviceName = 'd' * 64
          ..namespaces = namespaces
          ..otp = otp
          ..apkamPublicKey = base64Encode(Uint8List(_mlDsa65PublicKeyBytes))
          ..signingAlgo = 'mldsa65'
          ..apsk = _apskAdvertisement()
          ..metadata = {'keyPackage': _signedKeyPackage()}
          ..apkamKeysExpiryDuration = const Duration(days: 365))
        .buildCommand();
    expect(command.length, 27638, reason: 'the length the scenario states');
    final _Client client = await connect();

    client.send(command);

    final String answer = await client.answer();
    expect(answer, startsWith('data:'));
    expect(jsonDecode(answer.substring('data:'.length)),
        containsPair('enrollmentId', isNotEmpty));
  });

  test('A long command may follow the answer to a login', () async {
    final _Client client = await aliceClient();
    final String value = 'v' * 5000000;

    client.send('update:phone.wavi$alice $value\n');

    expect(await client.answer(), matches(RegExp(r'^data:\d+$')));
    final String? stored = (await keyValueStore.get('phone.wavi$alice'))!.data;
    expect(stored == value, isTrue);
  });

  test('Another atServer may send a long command once it has completed pol',
      () async {
    final _Client peer = await bobAtServer();

    peer.send('notify:$alice:phone.wavi$bob:${'v' * 5000000}\n');

    expect(await peer.answer(), 'data:success');
    final List<AtNotification> stored = await notifStore.iterate().toList();
    expect(stored.single.atValue, hasLength(5000000));
  });

  /// Expects [client]'s connection to be open, by a command it answers.
  Future<void> expectOpen(_Client client) async {
    client.send('info:brief\n');
    expect(await client.answer(), startsWith('data:'),
        reason: 'the connection stays open');
  }

  Future<int> notificationCount() async =>
      (await notifStore.iterate().toList()).length;

  /// The warnings the handler of notify: logs from here on.
  List<String> notifyWarnings() {
    final AtSignLogger logger = (atServer.verbHandlerManager!
            .getVerbHandler('notify:') as NotifyVerbHandler)
        .logger;
    final Level prior = logger.logger.level;
    logger.level = 'warning';
    final List<String> warnings = <String>[];
    final StreamSubscription<LogRecord> logs = logger.logger.onRecord
        .where((LogRecord r) => r.level == Level.WARNING)
        .listen((LogRecord r) => warnings.add(r.message));
    addTearDown(() async {
      logger.logger.level = prior;
      await logs.cancel();
    });
    return warnings;
  }

  group('A command that carries no value is at most 262,144 characters', () {
    for (final (String command, String part, String before, String after) in [
      ('llookup:', 'key', 'llookup:', '@alice'),
      ('delete:', 'key', 'delete:', '@alice'),
      ('scan', 'regex', 'scan ', ''),
      ('update:meta:', 'key', 'update:meta:', '@alice'),
      ('notify:status:', 'id', 'notify:status:', ''),
    ]) {
      test(
          'A command that carries no value is at most 262,144 characters: '
          '$command, $part', () async {
        final _Client client = await aliceClient();
        final int length = 2000000 - before.length - after.length;

        client.send('$before${'k' * length}$after\n');

        expect(await client.answer(), startsWith('error:AT0003'));
        await expectOpen(client);
      });
    }
  });

  group('A number has at most 18 digits', () {
    const String number = '1000000000000000000';
    for (final String command in [
      'update:ttl:$number:phone.wavi@alice v',
      'update:ttr:$number:phone.wavi@alice v',
      'notify:ttln:$number:@bob:phone.wavi@alice:v',
      'sync:from:$number',
      'monitor:$number',
      'noop:$number',
      'otp:get:ttl:$number',
    ]) {
      test('A number has at most 18 digits: $command', () async {
        final _Client client = await aliceClient();

        client.send('$command\n');

        expect(await client.answer(), startsWith('error:AT0003'));
        await expectOpen(client);
      });
    }
  });

  test("Another atServer's notification of a one-letter key is accepted",
      () async {
    final _Client peer = await bobAtServer();

    peer.send('notify:$alice:x$bob:v\n');

    expect(await peer.answer(), 'data:success');
    final List<AtNotification> stored = await notifStore.iterate().toList();
    expect(stored.single.notification, '$alice:x$bob');
    expect(stored.single.atValue, 'v');
  });

  group("Another atServer's text notification is dropped, whatever it holds",
      () {
    for (final (String what, String text) in [
      ('@alice:hello', '$alice:hello'),
      ('@alice:mail me@noon today', '$alice:mail me@noon today'),
      ('@alice:10::30', '$alice:10::30'),
      (
        '@alice: and two words with a carriage return between them',
        '$alice:two\rwords'
      ),
      ('@alice: and 5,000,000 characters', '$alice:${'t' * 5000000}'),
      ('hello, naming no recipient', 'hello'),
    ]) {
      test(
          "Another atServer's text notification is dropped, whatever it "
          'holds: $what', () async {
        final _Client peer = await bobAtServer();
        final List<String> warnings = notifyWarnings();

        peer.send('notify:id:n1:update:messageType:text:$text\n');

        expect(await peer.answer(), 'data:success');
        expect(await notificationCount(), 0);
        expect(warnings, [
          'Dropped text notification n1 from @bob: messageType:text is no '
              'longer supported'
        ]);
        await expectOpen(peer);
      });
    }
  });

  group("Another atServer's notification whose key is not an atKey is dropped",
      () {
    for (final (String what, String key) in [
      ('two colons together', 'pho::ne.wavi'),
      ('a carriage return', 'pho\rne.wavi'),
      ('U+2028', 'pho\u2028ne.wavi'),
      ('a blank', 'my key.wavi'),
      ('only blanks', '  '),
    ]) {
      test(
          "Another atServer's notification whose key is not an atKey is "
          'dropped: $what', () async {
        final _Client peer = await bobAtServer();
        final List<String> warnings = notifyWarnings();

        peer.send('notify:$alice:$key$bob:v\n');

        expect(await peer.answer(), 'data:success');
        expect(await notificationCount(), 0);
        expect(
            warnings.single,
            allOf(contains('from @bob:'),
                contains('its key is not a well-formed atKey')));
        await expectOpen(peer);
      });
    }
  });

  group("A line terminator in the value of another atServer's notification is "
      'an error', () {
    for (final (String what, String key) in [
      ('a well-formed key', 'phone.wavi'),
      ('a key that holds two colons', 'a::b'),
    ]) {
      test(what, () async {
        final _Client peer = await bobAtServer();

        peer.send('notify:$alice:$key$bob:v\rw\n');

        expect(await peer.answer(), startsWith('error:AT0003'));
        expect(await notificationCount(), 0);
        await expectOpen(peer);
      });
    }
  });

  group(
      'JSON that does not decode, or is not of the shape its verb takes, is a '
      'syntax error: a client that has not authenticated,', () {
    for (final String command in [
      'enroll:request:{',
      'enroll:request:{"appName":1}',
      'from:@alice:clientConfig:{',
      'from:@alice:clientConfig:{"version":"3.0.0"}}',
    ]) {
      test(command, () async {
        final _Client client = await connect();
        Future<List<String>> keys() async =>
            (await keyValueStore.getKeys()).toList();
        final List<String> before = await keys();

        client.send('$command\n');

        expect(await client.answer(), startsWith('error:AT0003'));
        await client.closed;
        expect(await keys(), before);
        expect(await notificationCount(), 0);
      });
    }
  });

  test("Another atServer's notification that cannot be read is an error",
      () async {
    final _Client peer = await bobAtServer();

    peer.send('notify:unknown:5:$alice:phone.wavi$bob:v\n');

    expect(await peer.answer(), startsWith('error:AT0003'));
    await expectOpen(peer);
  });

  /// Expects [client]'s [command] to be answered with an error [answered]
  /// matches, and an info:brief on another connection to be answered
  /// meanwhile, each within a second.
  Future<void> expectPrompt(
      _Client client, String command, Matcher answered) async {
    final _Client other = await connect();
    final Stopwatch clock = Stopwatch()..start();
    client.send(command);
    other.send('info:brief\n');

    await Future.wait(<Future<void>>[
      client.answer().then((String answer) => expect(answer, answered)),
      other.answer().then(
          (String answer) => expect(answer, startsWith('data:'))),
    ]);

    expect(clock.elapsedMilliseconds, lessThan(1000));
  }

  test('Recognising a command takes time in proportion to its length',
      () async {
    await expectPrompt(
        await connect(), 'pkam:${':' * 60000}\n', startsWith('error:'));
  });

  test('A passcode is read in time proportional to its length', () async {
    await expectPrompt(await aliceClient(), 'otp:put:${'a' * 60000}:\n',
        startsWith('error:AT0003'));
  });

  group('A line terminator inside a command is a syntax error', () {
    test(
        'A line terminator inside a command is a syntax error: a client that '
        'has not authenticated, pkam:, carriage return', () async {
      final _Client client = await connect();

      client.send('pkam:c2ln\rbmF0dXJl\n');

      expect(await client.answer(), startsWith('error:AT0003'));
      await client.closed;
    });

    for (final (String verb, String terminator, String command) in [
      ('notify:', 'carriage return', 'notify:@bob:pho\rne.wavi@alice:hello'),
      ('update:', 'U+2028', 'update:phone.wavi@alice hel\u2028lo'),
      ('llookup:', 'carriage return', 'llookup:pho\rne.wavi@alice'),
      ('notify:list:', 'carriage return', 'notify:list:pho\rne'),
      ('notify:remove:', 'carriage return', 'notify:remove:abc\rdef'),
      ('enroll:listns:', 'U+2028', 'enroll:listns:wa\u2028vi'),
    ]) {
      test(
          "A line terminator inside a command is a syntax error: @alice's "
          'authenticated client, $verb, $terminator', () async {
        final _Client client = await aliceClient();
        final int notifications = await notificationCount();

        client.send('$command\n');

        expect(await client.answer(),
            startsWith('error:AT0003-Invalid syntax : '));
        expect(await notificationCount(), notifications);
        await expectOpen(client);
      });
    }

    test('A line ended with a carriage return and a line feed is read',
        () async {
      final _Client client = await aliceClient();

      client.send('update:phone.wavi$alice hello\r\n');

      expect(await client.answer(), startsWith('data:'));
      expect((await keyValueStore.get('phone.wavi$alice'))!.data, 'hello');
      client.send('notify:status:abc\r\n');
      expect(await client.answer(), startsWith('data:'));
    });
  });
}

const int _mlDsa65PublicKeyBytes = 1952;
const int _mlDsa65SignatureBytes = 3309;
const int _mlKem1024PublicKeyBytes = 1568;
final String _kid = '0' * 16;

/// The `apsk` of an enrollment that signs with one ML-DSA-65 key.
Map<String, dynamic> _apskAdvertisement() => {
      'v': 1,
      'keys': [
        {
          'kid': _kid,
          'use': 'sign',
          'alg': 'mldsa65',
          'pub': base64Encode(Uint8List(_mlDsa65PublicKeyBytes)),
        }
      ],
    };

/// A key package holding one ML-KEM-1024 key, signed with ML-DSA-65.
Map<String, dynamic> _signedKeyPackage() {
  String encoded(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
  String encodedJson(Object json) => encoded(utf8.encode(jsonEncode(json)));
  return {
    'payload': encodedJson({
      'v': 1,
      'createdAt': '2026-12-26T15:00:00.123456Z',
      'keys': [
        {
          'kid': _kid,
          'use': 'enc',
          'alg': 'ml-kem-1024',
          'pub': base64Encode(Uint8List(_mlKem1024PublicKeyBytes)),
        }
      ],
      'suites': ['ml-kem-1024-rfc9180-v1'],
    }),
    'signatures': [
      {
        'protected': encodedJson({
          'alg': 'ML-DSA-65',
          'typ': 'at-key-package+jws',
          'kid': _kid,
          'iss': '$alice',
          'v': 1,
        }),
        'signature': encoded(Uint8List(_mlDsa65SignatureBytes)),
      }
    ],
  };
}

/// A client's end of a connection to the atServer.
class _Client {
  /// A client of a connection over [socket], or over [webSocket], which runs
  /// on [socket].
  _Client(this.socket, {WebSocket? webSocket})
      : _overWebSocket = webSocket != null {
    final Stream<List<int>> incoming =
        webSocket?.map((message) => utf8.encode(message as String)) ?? socket;
    incoming.listen(_bytes.add, onError: (Object _) => _end(), onDone: _end);
    socket.done.then((_) {}, onError: (Object _) {});
  }

  final Socket socket;
  final bool _overWebSocket;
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

  /// Sends [text], as one whole message over a WebSocket.
  void send(String text) => _overWebSocket
      ? _sendMessage(text, ended: true)
      : socket.add(utf8.encode(text));

  /// Sends [text] as the start of a WebSocket message that has not ended.
  void sendUnfinished(String text) => _sendMessage(text, ended: false);

  /// Sends [count] empty WebSocket pings in one write.
  void ping([int count = 1]) =>
      socket.add(<int>[for (int i = 0; i < count; i++) ..._pingFrame]);

  void _sendMessage(String text, {required bool ended}) =>
      socket.add(webSocketTextFrame(text, ended: ended));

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
