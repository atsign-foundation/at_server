import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

/// The scenario "An error answer is one line" of
/// features/outbound/answer_from_another_atserver.feature.
void main() {
  final handler = GlobalExceptionHandler.getInstance();
  final severalLines = KeyNotFoundException('first\nsecond\r\n\nthird');

  setUp(() {
    verbTestsSetUpLogging();
    AtSecondaryServerImpl.getInstance().currentAtSign = alice;
  });

  FakeInboundConnection peer({String? clientVersion}) {
    final metaData = InboundConnectionMetadata()
      ..isPolAuthenticated = true
      ..fromAtSign = bob;
    if (clientVersion != null) {
      metaData.clientVersion = clientVersion;
    }
    return FakeInboundConnection(FakeSocket(), metaData);
  }

  test('An error answer is one line', () async {
    final connection = peer();
    await handler.handle(severalLines, atConnection: connection);
    expect(connection.writes,
        ['error:AT0015-Exception: first second third\n@']);
  });

  test('An error answer is one line: written as JSON', () async {
    final connection = peer(clientVersion: '3.0.38');
    await handler.handle(severalLines, atConnection: connection);
    expect(connection.writes, [
      'error:{"errorCode":"AT0015",'
          '"errorDescription":"Exception: first\\nsecond\\r\\n\\nthird"}\n@'
    ]);
  });
}
