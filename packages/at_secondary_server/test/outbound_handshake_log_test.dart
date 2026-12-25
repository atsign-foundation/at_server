import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

void main() {
  verbTestsSetUpLogging();

  const twoLines = 'first line\nsecond line';
  const oneLine = r'first line\nsecond line';

  group('Given an atServer dialling another atServer', () {
    setUp(() async {
      // NOTE no test may reach the atDirectory.
      atServer.secondaryAddressFinder = MockSecondaryAddressFinder();
      await verbTestsSetUp();
      atServer.secondaryAddressFinder = mockSecondaryAddressFinder;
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
      bobAnswers(
          from: 'data:proof:$sessionName:$challenge', pol: 'data:$twoLines');
      await dialBob().connect();
      expect(logged.where((m) => m.startsWith('pol handshake failed')),
          ['pol handshake failed - handShakeResult was data:$oneLine']);

      bobAnswers(from: twoLines);
      await expectLater(
          dialBob().connect(),
          throwsA(isA<ConnectionInvalidException>()
              .having((e) => e.message, 'message', contains(twoLines))));
      expect(logged.where((m) => m.startsWith('Connection failed to $bob')), [
        allOf(contains(oneLine), isNot(contains('\n'))),
      ]);
    });
  });
}
