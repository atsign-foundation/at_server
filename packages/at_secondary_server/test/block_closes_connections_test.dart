import 'dart:async';
import 'dart:io';

import 'package:at_commons/at_commons.dart';
import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_pool.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/verb/handler/config_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/from_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/pol_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'certificate_test_utils.dart';
import 'test_utils.dart';

/// A connection that records the close it is asked for.
class _Connection extends DummyInboundConnection {
  bool closed = false;

  @override
  Future<void> close() async {
    closed = true;
  }
}

/// A connection from another atServer, which presented a certificate.
class _PeerConnection extends _Connection {
  _PeerConnection(this.underlying);

  @override
  final SecureSocket underlying;
}

/// Proves features/connections/block_closes_connections.feature.
void main() {
  late InboundConnectionPool pool;
  late ConfigVerbHandler handler;
  late _Connection owner;

  /// A pooled connection whose `from:` named [atSign], and which then sent
  /// a valid `pol` when [proved].
  _Connection from(String atSign, {bool proved = true}) {
    final connection = _Connection()
      ..metadata.from = true
      ..metadata.fromAtSign = atSign.toAtsign()
      ..metadata.isPolAuthenticated = proved;
    pool.add(connection);
    return connection;
  }

  setUpAll(() async => await verbTestsSetUpAll());
  setUp(() async {
    await verbTestsSetUp();
    pool = AtSecondaryServerImpl.getInstance().inboundConnectionManager.pool;
    handler = ConfigVerbHandler(keyValueStore, commitLog: atCommitLog);
    owner = _Connection()
      ..metadata.isAuthenticated = true
      ..metadata.authType = AuthType.cram;
    pool.add(owner);
  });
  tearDown(() async => await verbTestsTearDown());

  Future<void> block(String atSigns) async {
    await handler.process('config:block:add:$atSigns', owner);
    expect(owner.lastWrittenData, startsWith('data:success\n'));
  }

  test(
      'A block closes the connection the blocked atSign\'s atServer has proved',
      () async {
    final bobs = from('@bob');

    await block('@bob');

    expect(bobs.closed, true);
    expect(bobs.lastWrittenData, isNull);
    expect(pool.getConnections(), isNot(contains(bobs)));
  });

  test('A connection that has sent from: and not yet pol is closed too',
      () async {
    final bobs = from('@bob', proved: false);

    await block('@bob');

    expect(bobs.closed, true);
    expect(bobs.lastWrittenData, isNull);
  });

  test('A from: still running when the block is stored cannot complete pol',
      () async {
    await block('@bob');
    // The state such a from: leaves: answered, and not seen by the block.
    final bobs = from('@bob', proved: false);

    await expectLater(
        PolVerbHandler(keyValueStore, mockOutboundClientManager, cacheManager,
                accessLog: atAccessLog)
            .process('pol', bobs),
        throwsA(isA<BlockedConnectionException>()));

    expect(bobs.metadata.isPolAuthenticated, false);
    verifyZeroInteractions(mockOutboundClientManager);
  });

  test('A pol still running when the block is stored has its connection closed',
      () async {
    final bobs = from('@bob', proved: false);
    final reached = Completer<void>();
    final client = Completer<OutboundClient>();
    when(() => mockOutboundClientManager.getClient(bob, any(),
        handshakeRequired: false)).thenAnswer((_) {
      reached.complete();
      return client.future;
    });
    final pol = PolVerbHandler(
            keyValueStore, mockOutboundClientManager, cacheManager,
            accessLog: atAccessLog)
        .process('pol', bobs);
    unawaited(pol.catchError((_) {}));
    // The pol has read the block list and waits on @bob's atServer.
    await reached.future;

    await block('@bob');

    expect(bobs.closed, true);
    expect(pool.getConnections(), isNot(contains(bobs)));
    client.completeError(AtConnectException('gone'));
    await expectLater(pol, throwsA(isA<AtConnectException>()));
  });

  test('The block is stored before any connection is closed', () async {
    // A connection proved at the moment the block reaches the store.
    late _Connection bobs;
    unawaited(keyValueStore.changes.first.then((_) => bobs = from('@bob')));

    await block('@bob');

    expect(bobs.closed, true);
  });

  test('The next from: naming the blocked atSign is refused', () async {
    await block('@bob');
    final atDirectory = MockSecondaryAddressFinder();
    when(() => atDirectory.findSecondary(bob)).thenAnswer(
        (_) async => at_lookup.SecondaryAddress('bob.example.com', 1234));

    await expectLater(
        FromVerbHandler(keyValueStore,
                commitLog: atCommitLog,
                accessLog: atAccessLog,
                secondaryAddressFinder: atDirectory)
            .process('from:@bob',
                _PeerConnection(socketPresenting(sans: ['bob.example.com']))),
        throwsA(isA<BlockedConnectionException>()));
  });

  test('Connections of other atSigns, and the atSign\'s own, stay open',
      () async {
    final daves = from('@dave');
    final own = _Connection()
      ..metadata.fromAtSign = '@bob'.toAtsign()
      ..metadata.isAuthenticated = true
      ..metadata.enrollmentId = 'e1';
    pool.add(own);

    await block('@bob');

    expect(daves.closed, false);
    expect(own.closed, false);
    expect(owner.closed, false);
    expect(pool.getConnections(), containsAll([daves, own, owner]));
  });

  test('A command naming several atSigns closes the connections of each',
      () async {
    final bobs = from('@bob');
    final daves = from('@dave');

    await block('@bob @dave');

    expect(bobs.closed, true);
    expect(daves.closed, true);
  });

  test('A config:block:add that is refused closes nothing', () async {
    final bobs = from('@bob');
    final unprivileged = _Connection()..metadata.isAuthenticated = true;

    await expectLater(handler.process('config:block:add:@bob', unprivileged),
        throwsA(isA<UnAuthorizedException>()));

    expect(bobs.closed, false);
  });

  test('Unblocking and listing close nothing', () async {
    await block('@bob');
    final bobs = from('@bob');

    await handler.process('config:block:remove:@bob', owner);
    await handler.process('config:block:show', owner);

    expect(bobs.closed, false);
  });

  test('Notifications already received from the blocked atSign stay',
      () async {
    await notifStore.put(
        'n1',
        (AtNotificationBuilder()
              ..id = 'n1'
              ..fromAtSign = '@bob'
              ..toAtSign = alice
              ..notification = '$alice:phone.wavi@bob'
              ..type = NotificationType.received)
            .build());

    await block('@bob');

    expect((await notifStore.get('n1'))?.fromAtSign, '@bob');
  });

  test(
      'The atServer\'s own connections to the blocked atSign are left alone',
      () async {
    await block('@bob');

    verifyZeroInteractions(mockOutboundClientManager);
    verifyNever(() => mockOutboundConnection.close());
  });
}
