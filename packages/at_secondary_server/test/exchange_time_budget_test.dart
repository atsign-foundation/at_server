import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client_manager.dart';
import 'package:at_secondary/src/connection/outbound/outbound_connection_impl.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/server/server_context.dart';
import 'package:fake_async/fake_async.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

/// Catalogue: features/outbound/exchange_time_budget.feature
void main() {
  verbTestsSetUpLogging();

  setUp(() async {
    await verbTestsSetUp();
    AtSecondaryServerImpl.getInstance().serverContext = AtSecondaryContext()
      ..unauthenticatedOutboundIdleTimeMillis = 60000;
  });
  tearDown(() async => await verbTestsTearDown());

  test(
      'A remote atServer that goes quiet while a connection to it is opened'
      ' is given up on as the same budget passes', () {
    fakeAsync((async) {
      // Stands for the connection to @bob's atServer.
      final socket = InjectableSocket();
      final connection = OutboundConnectionImpl(socket, bob);
      when(() => mockOutboundConnectionFactory.createOutboundConnection(
          bobHost, bobPort, bob)).thenAnswer((_) async => connection);

      Object? error;
      OutboundClientManager(
              mockSecondaryAddressFinder, mockOutboundConnectionFactory)
          .getClient(bob, inboundConnection, handshakeRequired: true)
          .then<void>((_) {}, onError: (Object e) {
        error = e;
      });
      async.flushMicrotasks();
      socket.emit('data:{}\n');
      async.flushMicrotasks();
      expect(socket.written, ['to:$bob\n', 'from:$alice\n']);

      async.elapse(const Duration(seconds: 10));
      expect(error, isNull);
      expect(connection.metaData.isClosed, isFalse);

      async.elapse(const Duration(seconds: 3));
      expect(error, isA<ConnectionInvalidException>());
      expect(connection.metaData.isClosed, isTrue);
      expect(socket.destroyed, isTrue);
    });
  });
}
