import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_secondary/src/connection/inbound/inbound_connection_manager.dart';
import 'package:at_secondary/src/server/http_connections.dart';
import 'package:at_secondary/src/verb/executor/default_verb_executor.dart';
import 'package:at_secondary/src/verb/manager/verb_handler_manager.dart';
import 'package:at_server_spec/at_server_spec.dart' show InboundConnection;
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

const String _certs =
    '../../tools/build_virtual_environment/ve_base/contents/atsign/secondary/base/certs';

/// What a verb that needs a login is answered with before its syntax is read.
const String _needsLogin =
    'error:AT0401-Exception: Command cannot be executed without auth\n@';

/// Catalogue: features/authentication/login_needed_closes.feature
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

  /// A connection from which @bob's atServer has asked `from:@bob`, holding
  /// for `pol` a signature over the challenge it was given, or over something
  /// else when [verifies] is false.
  Future<_Client> bobAfterFrom({bool verifies = true}) async {
    final _Client peer = await connect(
        context: SecurityContext()
          ..useCertificateChain('$_certs/mtls/fullchain.pem')
          ..usePrivateKey('$_certs/mtls/privkey.pem'));
    peer.send('from:$bob\n');
    await peer.until(() => peer.unread.endsWith('\n@'), 'precondition: from:');
    expect(peer.unread, startsWith('data:proof:'),
        reason: 'precondition: from:');
    final List<String> parts =
        peer.unread.trim().split('\n').first.substring(11).split(':');
    peer.consume();
    final String signed = base64Encode(bobServerSigningKeypair.privateKey
        .createSHA256Signature(
            utf8.encode(verifies ? parts.last : 'something else')));
    when(() => mockOutboundConnection.write('lookup:${parts.first}\n'))
        .thenAnswer((_) async {
      socketOnDataFn('data:$signed\n@'.codeUnits);
    });
    when(() => mockOutboundConnection.write('lookup:signing_publickey$bob\n'))
        .thenAnswer((_) async {
      socketOnDataFn('data:${bobServerSigningKeypair.publicKey}\n@'.codeUnits);
    });
    return peer;
  }

  /// A connection on which @bob's atServer has completed pol.
  Future<_Client> bobAtServer() async {
    final _Client peer = await bobAfterFrom();
    peer.send('pol\n');
    await peer.until(
        () => peer.unread.endsWith('$bob@'), 'precondition: pol answered');
    peer.consume();
    return peer;
  }

  /// Expects [client] to be answered [answer] and nothing else, then closed.
  Future<void> expectRefusedThenClosed(_Client client, String answer) async {
    await client.closed;
    expect(client.unread, answer);
  }

  group(
      'A verb that needs a login is refused before its syntax is judged, and '
      'the connection closed', () {
    for (final String command in [
      'update:public:phone.wavi@alice 1',
      'update:bad',
      'delete:bad',
      'sync:bad',
      'notify:bad',
      'notify:status:abc123',
      'monitor:bad',
      'monitor bad bad bad',
      'otp:list',
      'llookup:bad',
      'plookup:bad',
      'config:bad',
      'stats:bad',
      'keys:bad',
      'batch:bad',
      'enroll:approve:{bad',
      'enroll:approve{bad',
      'enroll:approve{"enrollmentId":"e1"}',
      'enroll:deny:{bad',
      'enroll:revoke:{bad',
      'enroll:unrevoke:{bad',
      'enroll:update:{bad',
      'enroll:delete:{bad',
      'enroll:fetch:{bad',
      'enroll:list:{bad',
      'enroll:link',
      'enroll:listns',
      'enroll:infons',
      'enroll:foobar',
      'enroll:status:{bad',
    ]) {
      test(command, () async {
        final _Client client = await connect();

        client.send('$command\n');

        await expectRefusedThenClosed(client, _needsLogin);
      });
    }
  });

  test(
      'A login-only command from another atServer that has completed pol is '
      'refused and closes the connection', () async {
    final _Client peer = await bobAtServer();

    peer.send('update:public:phone.wavi$alice 1\n');

    await expectRefusedThenClosed(peer, _needsLogin);
    expect(await (await keyValueStore.getKeys()).toList(),
        isNot(contains('public:phone.wavi$alice')));
  });

  test('A refused pol is answered and closes the connection', () async {
    final _Client peer = await bobAfterFrom(verifies: false);

    peer.send('pol\n');

    await expectRefusedThenClosed(
        peer, 'error:AT0401-Exception: Pol Authentication Failed\n@');
  });

  test(
      'A scan naming another atSign without a login is refused and closes the '
      'connection', () async {
    final _Client client = await connect();

    client.send('scan:$bob\n');

    await expectRefusedThenClosed(
        client,
        'error:AT0401-Exception: Scan to another atSign cannot be performed'
        ' without auth\n@');
  });

  group('A command sent behind a refused one is not run', () {
    /// Whether a `from:@alice` has stored its challenge.
    Future<bool> challengeStored() async =>
        await (await keyValueStore.getKeys())
            .any((String key) => key.startsWith('private:_'));

    for (final (String refused, String answer) in [
      ('update:public:phone.wavi@alice 1', _needsLogin),
      (
        'scan:@bob',
        'error:AT0401-Exception: Scan to another atSign cannot be performed'
            ' without auth\n@'
      ),
    ]) {
      test(
          'a connection that has not logged in sends $refused and then '
          'from:@alice', () async {
        final _Client client = await connect();
        expect(await challengeStored(), isFalse, reason: 'precondition');

        client.send('$refused\nfrom:$alice\n');

        await expectRefusedThenClosed(client, answer);
        await Future.delayed(const Duration(milliseconds: 100));
        expect(await challengeStored(), isFalse, reason: 'from: was not run');
      });
    }

    test(
        "another atServer's connection that completed pol sends "
        'update:public:phone.wavi@alice 1 and then a notify', () async {
      final _Client peer = await bobAtServer();

      peer.send('update:public:phone.wavi$alice 1\n'
          'notify:$alice:phone.wavi$bob:v\n');

      await expectRefusedThenClosed(peer, _needsLogin);
      await Future.delayed(const Duration(milliseconds: 100));
      expect(await notifStore.iterate().toList(), isEmpty,
          reason: 'the notify was not run');
    });
  });
}

/// A client's end of a connection to the atServer.
class _Client {
  _Client(this.socket) {
    socket.listen(_bytes.addAll,
        onError: (Object _) => _end(), onDone: _end);
    socket.done.then((_) {}, onError: (Object _) {});
  }

  final SecureSocket socket;
  final List<int> _bytes = <int>[];
  final Completer<void> _ended = Completer<void>();
  int _consumed = 0;

  String get received => utf8.decode(_bytes);

  /// What has arrived since [consume] was last called.
  String get unread => received.substring(_consumed);

  /// Completes once the atServer has closed the connection.
  Future<void> get closed => _ended.future.timeout(const Duration(seconds: 5),
      onTimeout: () => fail('the atServer did not close the connection;'
          ' received "$unread"'));

  void send(String text) => socket.add(utf8.encode(text));

  void consume() => _consumed = received.length;

  /// Returns once [done] is true, failing after ten seconds.
  Future<void> until(bool Function() done, String what) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!done()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('$what: received "$unread"');
      }
      await Future.delayed(const Duration(milliseconds: 5));
    }
  }

  void _end() {
    if (!_ended.isCompleted) {
      _ended.complete();
    }
  }
}
