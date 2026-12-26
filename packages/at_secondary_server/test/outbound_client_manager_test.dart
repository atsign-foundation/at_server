import 'dart:io';

import 'package:at_secondary/src/connection/inbound/inbound_connection_impl.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client_manager.dart';
import 'package:at_secondary/src/connection/outbound/outbound_connection_impl.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/server/server_context.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

void main() {
  FakeSocket mockSocket_1 = FakeSocket();
  FakeSocket mockSocket_2 = FakeSocket();
  late OutboundClientManager clientManager;

  verbTestsSetUpLogging();

  setUp(() {
    var serverContext = AtSecondaryContext();
    serverContext.unauthenticatedInboundIdleTimeMillis = 50;
    serverContext.unauthenticatedOutboundIdleTimeMillis = 30;
    AtSecondaryServerImpl.getInstance().serverContext = serverContext;
    clientManager = OutboundClientManager(
      RefusingSecondaryAddressFinder(),
      DefaultOutboundConnectionFactory(clientCertificateRequired: false),
    );
  });

  group('A group of outbound client manager tests', () {
    test('test outbound client manager - create new client ', () async {
      var inboundConnection = InboundConnectionImpl(mockSocket_1, 'aaa');
      clientManager.poolSize = 5;
      final OutboundClient outBoundClient = await clientManager.getClient(
        '@bob',
        inboundConnection,
        handshakeRequired: false,
        connect: false,
      );
      expect(outBoundClient.toAtSign, '@bob');
      expect(clientManager.getActiveConnectionSize(), 1);
    });

    test(
        'test outbound client manager - inbound is closed, outbound client is invalid',
        () async {
      final InboundConnectionImpl inboundConnection =
          InboundConnectionImpl(mockSocket_1, 'aaa');
      clientManager.poolSize = 5;
      final OutboundClient outBoundClient_1 = await clientManager.getClient(
        '@bob',
        inboundConnection,
        handshakeRequired: true,
        connect: false,
      );
      await inboundConnection.close();
      expect(outBoundClient_1.isInValid(), true);
    });

    test(
        'test outbound client manager - outbound client is closed, inbound is still valid',
        () async {
      var inboundConnection = InboundConnectionImpl(mockSocket_1, 'aaa');
      clientManager.poolSize = 5;
      final OutboundClient outBoundClient_1 = await clientManager.getClient(
        'bob',
        inboundConnection,
        handshakeRequired: false,
        connect: false,
      );
      outBoundClient_1.outboundConnection =
          OutboundConnectionImpl(mockSocket_2, 'bob');
      outBoundClient_1.close();
      expect(inboundConnection.isInValid(), false);
    });

    test(
        'test outbound client manager - outbound client is idle and becomes invalid',
        () async {
      var inboundConnection = InboundConnectionImpl(mockSocket_1, 'aaa');
      clientManager.poolSize = 5;
      final OutboundClient outBoundClient_1 = await clientManager.getClient(
        'bob',
        inboundConnection,
        handshakeRequired: false,
        connect: false,
      );
      outBoundClient_1.outboundConnection =
          OutboundConnectionImpl(mockSocket_2, 'bob');
      expect(outBoundClient_1.isInValid(), false);
      sleep(Duration(
          milliseconds: AtSecondaryServerImpl.getInstance()
                  .serverContext!
                  .unauthenticatedOutboundIdleTimeMillis ~/
              2));
      expect(outBoundClient_1.isInValid(), false);
      sleep(Duration(
          milliseconds: AtSecondaryServerImpl.getInstance()
                      .serverContext!
                      .unauthenticatedOutboundIdleTimeMillis ~/
                  2 +
              1));
      expect(outBoundClient_1.isInValid(), true);
    });
  });
}
