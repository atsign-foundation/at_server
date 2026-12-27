import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_impl.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/connection/outbound/outbound_connection_impl.dart';
import 'package:at_secondary/src/connection/outbound/outbound_message_listener.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/server/server_context.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:fake_async/fake_async.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

/// The scenarios of features/outbound/answer_from_another_atserver.feature.
/// In the lookups an [InjectableSocket] stands for the connection to @bob's
/// atServer; in the handshakes a mock connection does.
void main() {
  verbTestsSetUpLogging();

  /// The most bytes one answer may be.
  const bound = 10240000;

  group('lookup:', () {
    late InjectableSocket socket;
    late OutboundClient client;

    setUp(() {
      AtSecondaryServerImpl.getInstance().serverContext = AtSecondaryContext()
        ..unauthenticatedOutboundIdleTimeMillis = 60000;
      socket = InjectableSocket();
      client = _connectedClient(socket);
    });

    bool isClosed() => client.outboundConnection!.metaData.isClosed;

    /// Sends a lookup, and returns its result once @bob's atServer has sent
    /// each of [reads].
    Future<String?> lookUp(List<List<int>> reads) async {
      final result = client.lookUp('all:key$bob', handshake: false);
      result.ignore();
      await pumpEventQueue(times: 5);
      reads.forEach(socket.emitBytes);
      return result;
    }

    Future<void> expectNextLookupAnswered() async =>
        expect(await lookUp([utf8.encode('data:next\n$alice@')]), 'data:next');

    const firstLine = 'An answer from another atServer is its first line';

    test('$firstLine: data:value', () async {
      expect(await lookUp([utf8.encode('data:value\nsecond line\n$alice@')]),
          'data:value');
      await expectNextLookupAnswered();
    });

    test('$firstLine: error:AT0015-not found', () async {
      await expectLater(
          lookUp([utf8.encode('error:AT0015-not found\nsecond line\n$alice@')]),
          throwsA(isA<KeyNotFoundException>()
              .having((e) => e.message, 'message', 'not found')));
      await expectNextLookupAnswered();
    });

    for (final text in ['5', '{}', '{"errorCode":15,"errorDescription":"x"}']) {
      test('an error: answer holding the JSON $text fails the lookup',
          () async {
        await expectLater(lookUp([utf8.encode('error:$text\n$alice@')]),
            throwsA(isA<AtConnectException>()));
        expect(isClosed(), isFalse);
        await expectNextLookupAnswered();
      });
    }

    test('An answer is read as soon as its line end arrives', () {
      fakeAsync((async) {
        String? result;
        client
            .lookUp('all:key$bob', handshake: false)
            .then((value) => result = value);
        async.flushMicrotasks();
        socket.emit('data:value\n');
        async.flushMicrotasks();

        expect(result, 'data:value');
        expect(async.elapsed, Duration.zero);
      });
    });

    test(
        'An answer is the same however its bytes arrive: '
        'a prompt cut inside a character', () async {
      final prompt = utf8.encode('@🦄é@');
      for (var cut = 0; cut <= prompt.length; cut++) {
        expect(
            await lookUp([
              [...utf8.encode('data:one\n'), ...prompt.sublist(0, cut)]
            ]),
            'data:one',
            reason: 'cut at $cut');
        expect(
            await lookUp([
              [...prompt.sublist(cut), ...utf8.encode('data:two\n')]
            ]),
            'data:two',
            reason: 'cut at $cut');
      }
    });

    test('An answer is the same however its bytes arrive', () async {
      final first = utf8.encode('data:{"d":"a@b:c"}\n$alice@');
      final second = utf8.encode('data:é@\n$alice@');
      final lineEnd = first.indexOf(10) + 1;

      for (var cut = 1; cut <= first.length; cut++) {
        for (var split = 1; split <= second.length; split++) {
          final reason = 'first cut at $cut, second at $split';
          // What is left of the first answer's prompt when the second lookup
          // is sent arrives after it.
          final arrived = cut < lineEnd ? lineEnd : cut;
          final late = first.sublist(arrived);

          expect(
              await lookUp([
                first.sublist(0, cut),
                if (cut < arrived) first.sublist(cut, arrived),
              ]),
              'data:{"d":"a@b:c"}',
              reason: reason);
          expect(
              await lookUp([
                if (split.isEven) late,
                [if (split.isOdd) ...late, ...second.sublist(0, split)],
                second.sublist(split),
              ]),
              'data:é@',
              reason: reason);
        }
      }
      expect(isClosed(), false);
    });

    test('What another atServer sends between requests is not kept', () async {
      expect(await lookUp([utf8.encode('data:value\n$alice@')]), 'data:value');

      // Holding these would pass the bound, and close the connection.
      for (var i = 0; i < 20; i++) {
        socket.emitBytes(List.filled(1000000, 120));
      }
      await pumpEventQueue();

      expect(isClosed(), false);
      await expectNextLookupAnswered();
    });

    for (final (name, answer) in [
      ('a blank line', '\n'),
      ('hello', 'hello\n')
    ]) {
      test(
          'An answer that is not data: or error: fails the request:'
          ' $name', () async {
        await expectLater(
            lookUp([utf8.encode(answer)]),
            throwsA(isA<AtConnectException>().having(
                (e) => e.message,
                'message',
                startsWith("Unexpected response '${answer.trim()}'"))));
        expect(isClosed(), true);
      });
    }

    test('a long unexpected answer is quoted by its first 2,100 characters',
        () async {
      await expectLater(
          lookUp([utf8.encode('${'x' * 5000}\n')]),
          throwsA(isA<AtConnectException>().having((e) => e.message, 'message',
              startsWith("Unexpected response '${'x' * 2100}...' from"))));
    });

    test('An answer longer than the bound fails the request', () async {
      await expectLater(lookUp([List.filled(bound + 1, 120)]),
          throwsA(isA<AtConnectException>()));
      expect(isClosed(), true);
    });

    test('an answer as long as the bound is read whole', () async {
      final answer = 'data:'.padRight(bound, 'x');
      final result = await lookUp([
        utf8.encode(answer),
        utf8.encode('\n$alice@'),
      ]);
      expect(result == answer, true);
      expect(isClosed(), false);
    });
  });

  group('pol:', () {
    setUp(() async => await verbTestsSetUp());
    tearDown(() async => await verbTestsTearDown());

    /// Dials @bob, whose atServer sends [reads] in answer to `pol`, and
    /// [fromPrompt] straight after its answer to `from:`.
    Future<OutboundClient> dialBob(List<List<int>> reads,
        {String fromPrompt = '@'}) async {
      final sessionName = '${SecondaryUtil.makeSessionId()}$alice';
      final challenge = SecondaryUtil.buildBoundPolChallenge(bob);
      when(() => mockOutboundConnection.write(any()))
          .thenAnswer((invocation) async {
        final String request = invocation.positionalArguments.first;
        if (request == 'from:$alice\n') {
          socketOnDataFn(
              utf8.encode('data:proof:$sessionName:$challenge\n$fromPrompt'));
        } else if (request == 'pol\n') {
          reads.forEach(socketOnDataFn);
        } else {
          socketOnDataFn(utf8.encode('error:AT0001-Mock : no answer\n@'));
        }
      });
      final client = OutboundClient(inboundConnection, bob,
          mockSecondaryAddressFinder, true, mockOutboundConnectionFactory);
      await client.connect();
      return client;
    }

    /// Expects the handshake to fail for [reason], without waiting for more
    /// to arrive, and the connection to be closed.
    Future<void> expectRefused(List<List<int>> reads, String reason) async {
      await expectLater(
          dialBob(reads),
          throwsA(isA<ConnectionInvalidException>()
              .having((e) => e.message, 'message', contains(reason))));
      verify(() => mockOutboundConnection.close());
    }

    test('The answer to pol is the prompt naming this atServer', () async {
      final prompt = utf8.encode('$alice@');
      for (var split = 1; split <= prompt.length; split++) {
        final reads = [prompt.sublist(0, split), prompt.sublist(split)];
        expect((await dialBob(reads)).isHandShakeDone, true,
            reason: 'split at $split');

        final late = [
          [64, ...reads.first],
          reads.last
        ];
        expect((await dialBob(late, fromPrompt: '')).isHandShakeDone, true,
            reason: 'split at $split, behind the prompt after from:');
      }
    });

    test(
        "An answer to pol that is not this atServer's prompt fails the"
        ' handshake', () async {
      await expectRefused(
          [utf8.encode('@carol@')], "Unexpected response '@carol@'");
    });

    test(
        'an answer to pol that ends before the prompt is whole fails the'
        ' handshake', () async {
      await expectRefused([utf8.encode('@al\n')], "Unexpected response '@al'");
    });

    test('an error: answer to pol is that error, however its bytes arrive',
        () async {
      final answer = utf8.encode('@error:AT0401-not authenticated\n@');
      for (var split = 1; split < answer.length; split++) {
        await expectRefused([answer.sublist(0, split), answer.sublist(split)],
            'not authenticated');
      }
    });
  });
}

/// A client of @bob's atServer connected over [socket].
OutboundClient _connectedClient(InjectableSocket socket) {
  final client = OutboundClient(
    InboundConnectionImpl(FakeSocket(), alice),
    bob,
    RefusingSecondaryAddressFinder(),
    false,
    DefaultOutboundConnectionFactory(clientCertificateRequired: false),
  )..outboundConnection = OutboundConnectionImpl(socket, bob);
  client.messageListener = OutboundMessageListener(client);
  client.messageListener.listen();
  return client;
}
