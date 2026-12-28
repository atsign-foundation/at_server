import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/connection/outbound/outbound_connection.dart';
import 'package:at_secondary/src/connection/outbound/outbound_connection_impl.dart';
import 'package:at_secondary/src/connection/outbound/outbound_message_listener.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

class MockOutboundClient extends Mock implements OutboundClient {}

class MockOutboundConnectionImpl extends Mock
    implements OutboundConnectionImpl {}

class MockAtConnectionMetaData extends Mock implements AtConnectionMetaData {}

void main() {
  verbTestsSetUpLogging();

  OutboundClient mockClient = MockOutboundClient();
  OutboundSocketConnection mockConnection = MockOutboundConnectionImpl();
  AtConnectionMetaData mockMeta = MockAtConnectionMetaData();

  setUp(() {
    reset(mockClient);
    when(() => mockClient.toAtSign).thenReturn(alice);
    when(() => mockClient.toPort).thenReturn('25000');
    when(() => mockClient.toHost).thenReturn('localhost');
    when(() => mockClient.outboundConnection).thenReturn(mockConnection);
    when(() => mockConnection.metaData).thenReturn(mockMeta);
    when(() => mockConnection.closed)
        .thenAnswer((_) => Completer<void>().future);
    when(() => mockMeta.isStale).thenReturn(false);
    when(() => mockMeta.isClosed).thenReturn(false);
  });

  /// Byte streams a peer atServer actually puts on an outbound connection.
  /// Every shape here is traceable to a writer in lib/src/verb/handler: the
  /// response handlers append `\n` then the prompt, which is `@` while the
  /// connection is unauthenticated and `@<atSign>@` once pol has run.
  final corpus = <String, String>{
    'lookup response, unauthenticated prompt': 'data:+1 555 0100\n@',
    'lookup response, pol-authenticated prompt': 'data:+1 555 0100\n$alice@',
    'all: response carrying JSON': 'data:{"key":"phone$alice","data":"+1"}\n$alice@',
    'a value containing an atSign': 'data:{"k":"mail@example.com"}\n$alice@',
    'a value that both starts and ends with an atSign':
        'data:{"k":"@bob and @carol@"}\n$alice@',
    'from: proof response': 'data:proof:sess$alice:challenge-text\n@',
    'error with a code': 'error:AT0015-key not found\n$alice@',
    'error as JSON': 'error:{"errorCode":"AT0015","errorDescription":"nope"}\n$alice@',
    'a null value': 'data:null\n$alice@',
    'an empty data payload': 'data:\n$alice@',
    'a scan response listing keys':
        'data:["phone$alice","email$alice"]\n$alice@',
  };

  /// What one byte stream is read as under one segmentation, an error answer
  /// as its exception.
  Future<String> answerIn(String wire, List<int> splitPoints) async {
    var bytes = utf8.encode(wire);
    var listener = OutboundMessageListener(mockClient)..beginExchange();
    var start = 0;
    for (var p in [...splitPoints, bytes.length]) {
      await listener.messageHandler(bytes.sublist(start, p));
      start = p;
    }
    try {
      return await listener.read(
          maxWaitMilliSeconds: 200, transientWaitTimeMillis: 200);
    } on AtException catch (e) {
      return '${e.runtimeType}: ${e.message}';
    }
  }

  /// What each stream MUST frame to, written out by hand. These anchor the
  /// invariance checks below: without them, a parser that framed nothing at
  /// all would be perfectly segmentation-invariant.
  final expected = <String, String>{
    'lookup response, unauthenticated prompt': 'data:+1 555 0100',
    'lookup response, pol-authenticated prompt': 'data:+1 555 0100',
    'all: response carrying JSON': 'data:{"key":"phone$alice","data":"+1"}',
    'a value containing an atSign': 'data:{"k":"mail@example.com"}',
    'a value that both starts and ends with an atSign':
        'data:{"k":"@bob and @carol@"}',
    'from: proof response': 'data:proof:sess$alice:challenge-text',
    'error with a code': 'KeyNotFoundException: key not found',
    'error as JSON': 'KeyNotFoundException: nope',
    'a null value': 'data:null',
    'an empty data payload': 'data:',
    'a scan response listing keys': 'data:["phone$alice","email$alice"]',
  };

  group('framing is invariant under however the network splits the bytes', () {
    test('every response shape frames to what it should, delivered whole',
        () async {
      for (var entry in corpus.entries) {
        var newOut = await answerIn(entry.value, []);
        expect(newOut, expected[entry.key],
            reason: 'baseline wrong for "${entry.key}" -- every invariance'
                ' check below is measured against this, so it has to be right'
                ' first');
      }
    });

    test('and to the same thing at every single split point', () async {
      var broken = <String>[];
      for (var entry in corpus.entries) {
        var length = utf8.encode(entry.value).length;
        for (var split = 1; split < length; split++) {
          var newOut = await answerIn(entry.value, [split]);
          if (newOut != expected[entry.key]) {
            broken.add('${entry.key} @split=$split of $length -> $newOut');
          }
        }
      }
      expect(broken, isEmpty,
          reason: 'a peer that answers correctly must be read correctly'
              ' regardless of where TCP happens to cut:\n'
              '${broken.take(12).join('\n')}');
    });

    test('and at every pair of split points', () async {
      var broken = <String>[];
      for (var entry in corpus.entries) {
        var length = utf8.encode(entry.value).length;
        for (var a = 1; a < length; a++) {
          for (var b = a + 1; b < length; b++) {
            var newOut = await answerIn(entry.value, [a, b]);
            if (newOut != expected[entry.key]) {
              broken.add('${entry.key} @splits=$a,$b -> $newOut');
            }
          }
        }
      }
      expect(broken, isEmpty,
          reason: 'two-way splits:\n${broken.take(12).join('\n')}');
    });

    test('and when delivered one byte at a time', () async {
      for (var entry in corpus.entries) {
        var length = utf8.encode(entry.value).length;
        var newOut = await answerIn(
            entry.value, List.generate(length - 1, (i) => i + 1));
        expect(newOut, expected[entry.key],
            reason: 'byte-at-a-time delivery of "${entry.key}"');
      }
    });

    test('and under randomised segmentation', () async {
      var random = Random(20260826); // fixed seed, so a failure reproduces
      var broken = <String>[];
      for (var entry in corpus.entries) {
        var length = utf8.encode(entry.value).length;
        for (var trial = 0; trial < 300; trial++) {
          var points = <int>{};
          for (var i = 0; i < random.nextInt(6); i++) {
            points.add(1 + random.nextInt(length - 1));
          }
          var sorted = points.toList()..sort();
          var newOut = await answerIn(entry.value, sorted);
          if (newOut != expected[entry.key]) {
            broken.add('${entry.key} @$sorted -> $newOut');
          }
        }
      }
      expect(broken, isEmpty,
          reason: 'randomised segmentation:\n${broken.take(12).join('\n')}');
    });
  });
}
