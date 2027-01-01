import 'dart:convert';

import 'package:at_functional_test/connection/outbound_connection_wrapper.dart';
import 'package:test/test.dart';

/// A list for a test's connections, each closed and dropped from it in a
/// tearDown this registers.
List<OutboundConnectionFactory> closedInTearDown() {
  final List<OutboundConnectionFactory> open = [];
  tearDown(() async {
    for (final c in open) {
      try {
        await c.close();
      } on Exception {
        // NOTE the atServer may have closed the connection already.
      }
    }
    open.clear();
  });
  return open;
}

/// The entries of the batch [answer].
List<dynamic> entriesOf(String answer) {
  expect(answer, startsWith('data:['));
  return jsonDecode(answer.substring('data:'.length));
}
