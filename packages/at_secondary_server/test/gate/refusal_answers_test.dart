import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/verb/handler/lookup_verb_handler.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import '../atsign_bound_harness.dart'
    show Connection, aliceClient, peer, unauthenticated;
import '../test_utils.dart';

/// How an atServer answers a command that ends in a gate refusal.
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  setUp(() async => await verbTestsSetUp());

  tearDown(() async => await verbTestsTearDown());

  for (final (String code, String description, AtException refusal) in [
    ('AT0033', 'Not accepted', NotAcceptedException('no')),
    ('AT0034', 'Quarantine limit reached', QuarantineLimitException('no')),
    ('AT0035', 'Too large for quarantine', QuarantineSizeException('no')),
  ]) {
    test(
        "Given a client looking up @bob's key, when @bob's atServer answers"
        ' $code, then the client is answered $code and keeps its connection',
        () async {
      when(() => mockOutboundConnection.write('lookup:all:msg.chat$bob\n'))
          .thenAnswer((_) async => socketOnDataFn(
              'error:$code-Exception: $description\n$alice@'.codeUnits));
      final Connection client = aliceClient();

      try {
        await LookupVerbHandler(
                keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
                accessLog: atAccessLog)
            .process('lookup:msg.chat$bob', client);
        fail('the lookup was not refused');
      } on AtException catch (e) {
        await GlobalExceptionHandler.getInstance()
            .handle(e, atConnection: client);
      }

      expect(client.writes, [
        'error:$code-$description : Exception: $description\n$alice@',
      ]);
      expect(client.closeCount, 0);
    });

    test(
        'Given a connection, when its command is refused with $code, then it is'
        ' answered $code and stays open, logged in or not', () async {
      for (final Connection connection in [peer(bob), unauthenticated()]) {
        await GlobalExceptionHandler.getInstance()
            .handle(refusal, atConnection: connection);

        expect(connection.writes, ['error:$code-Exception: no\n@']);
        expect(connection.closeCount, 0);
      }
    });
  }
}
