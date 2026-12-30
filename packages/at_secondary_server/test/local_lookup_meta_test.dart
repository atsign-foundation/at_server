import 'package:at_secondary/src/verb/handler/local_lookup_verb_handler.dart';
import 'package:test/test.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:at_commons/at_commons.dart';

import 'test_utils.dart';

void main() {
  verbTestsSetUpLogging();

  group('A group of llookup meta verb tests', () {
    setUp(() async {
      await verbTestsSetUp();
    });

    tearDown(() async {
      await verbTestsTearDown();
    });

    test('test llookup meta', () {
      var command = 'llookup:meta:email@colin';
      var paramsMap = getVerbParam(command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], 'colin');
      expect(paramsMap[AtConstants.operation], 'meta');
    });

    test('test llookup all', () {
      var command = 'llookup:all:@bob:email@colin';
      var paramsMap = getVerbParam(command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], 'colin');
      expect(paramsMap[AtConstants.operation], 'all');
    });

    test('test llookup data', () {
      var command = 'llookup:email@colin';
      var paramsMap = getVerbParam(command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], 'colin');
      expect(paramsMap[AtConstants.operation], null);
    });

    test('test llookup meta command accept test without operation', () {
      var command = 'llookup:location$alice';
      var handler = LocalLookupVerbHandler(keyValueStore, enMgr);
      var result = handler.accept(command);
      expect(result, true);
    });

    test('test llookup meta command accept test for meta', () {
      var command = 'llookup:meta:location$alice';
      var handler = LocalLookupVerbHandler(keyValueStore, enMgr);
      var result = handler.accept(command);
      expect(result, true);
    });

    test('test llookup meta command accept test for all', () {
      var command = 'llookup:all:location$alice';
      var handler = LocalLookupVerbHandler(keyValueStore, enMgr);
      var result = handler.accept(command);
      expect(result, true);
    });

    test('test llookup key- no atSign', () {
      var command = 'llookup:meta:location';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test llookup with out atSign', () {
      var command = 'llookup:meta:location@';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test llookup with out atSign for al', () {
      var command = 'llookup:all:email@';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test llookup with emoji-invalid syntax', () {
      var command = 'llookup:meta:email🐼';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test llookup key- invalid keyword', () {
      var command = 'lokup:location$alice';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });
  });
}
