import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'command_parser_differential_test.dart' as generated;
import 'command_parser_test.dart' as examples;
import 'test_utils.dart';

void main() {
  setUpAll(() async => await verbTestsSetUpAll());
  setUp(() async => await setUpAtSignBound());
  tearDown(() async => await verbTestsTearDown());

  for (final CommandVerb verb in CommandVerb.values) {
    test(
        'Given a command of the verb ${verb.name}, then only its handler takes it',
        () {
      for (final String command in [
        ...examples.accepted[verb]!.keys,
        ...?examples.refused[verb],
      ]) {
        final handler = verbs.verbHandlers
            .where((h) => h.accept(command))
            .single as AbstractVerbHandler;

        expect(handler.commandVerb, verb, reason: command);
        expect(handler.getVerb().runtimeType,
            generated.specifications[verb].runtimeType,
            reason: command);
        expect(verbs.getVerbHandler(command), same(handler));
      }
    });
  }
}
