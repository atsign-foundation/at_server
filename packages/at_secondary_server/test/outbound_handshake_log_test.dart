import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

void main() {
  verbTestsSetUpLogging();

  // A carriage return: an answer ends at its first \n.
  const twoLines = 'first line\rsecond line';
  const oneLine = r'first line\rsecond line';

  group('Given an atServer dialling another atServer', () {
    setUp(() async {
      await verbTestsSetUp();
    });
    tearDown(() async => await verbTestsTearDown());

    /// @bob's atServer answers `from:` with [from] and `pol` with [pol].
    void bobAnswers({required String from, String pol = ''}) {
      when(() => mockOutboundConnection.write(any()))
          .thenAnswer((invocation) async {
        final String request = invocation.positionalArguments.first;
        if (request == 'from:$alice\n') {
          socketOnDataFn(utf8.encode('$from\n@'));
        } else if (request == 'pol\n') {
          socketOnDataFn(utf8.encode('$pol\n@'));
        } else {
          socketOnDataFn('error:AT0001-Mock : no answer\n$alice@'.codeUnits);
        }
      });
    }

    OutboundClient dialBob() => OutboundClient(inboundConnection, bob,
        mockSecondaryAddressFinder, true, mockOutboundConnectionFactory);

    test('when an answer contains a line break, then it is logged on one line',
        () async {
      final prior = OutboundClient.logger.logger.level;
      OutboundClient.logger.level = 'info';
      final logged = <String>[];
      final sub = OutboundClient.logger.logger.onRecord
          .listen((r) => logged.add(r.message));
      addTearDown(() async {
        await sub.cancel();
        OutboundClient.logger.logger.level = prior;
      });

      final sessionName = '${SecondaryUtil.makeSessionId()}$alice';
      final challenge = SecondaryUtil.buildBoundPolChallenge(bob);
      final refused = throwsA(isA<ConnectionInvalidException>()
          .having((e) => e.message, 'message', contains(twoLines)));

      bobAnswers(
          from: 'data:proof:$sessionName:$challenge', pol: 'data:$twoLines');
      await expectLater(dialBob().connect(), refused);

      bobAnswers(from: twoLines);
      await expectLater(dialBob().connect(), refused);

      final onOneLine = allOf(contains(oneLine), isNot(contains('\r')));
      expect(logged.where((m) => m.startsWith('Connection failed to $bob')),
          [onOneLine, onOneLine]);
    });
  });
}
