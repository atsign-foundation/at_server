import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/caching/cache_manager.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client_manager.dart';
import 'package:at_secondary/src/verb/handler/proxy_lookup_verb_handler.dart';
import 'package:test/test.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:at_commons/at_commons.dart';

import 'test_utils.dart';

void main() {
  AtKeyValueStore<String, AtData, AtMetaData?> mockKeyStore =
      MockAtKeyValueStore();
  OutboundClientManager mockOutboundClientManager = MockOutboundClientManager();
  AtCacheManager mockAtCacheManager = MockAtCacheManager();

  group('A group of plookup meta verb tests', () {
    test('test plookup meta', () {
      var command = 'plookup:meta:email@colin';
      var paramsMap = getVerbParam(command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], 'colin');
      expect(paramsMap[AtConstants.operation], 'meta');
    });

    test('test plookup all', () {
      var command = 'plookup:all:email@colin';
      var paramsMap = getVerbParam(command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], 'colin');
      expect(paramsMap[AtConstants.operation], 'all');
    });

    test('test plookup data', () {
      var command = 'plookup:email@colin';
      var paramsMap = getVerbParam(command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], 'colin');
      expect(paramsMap[AtConstants.operation], null);
    });

    test('test plookup meta command accept test without operation', () {
      var command = 'plookup:location$alice';
      var handler = ProxyLookupVerbHandler(
          mockKeyStore, mockOutboundClientManager, mockAtCacheManager,
          accessLog: atAccessLog);
      var result = handler.accept(command);
      expect(result, true);
    });

    test('test plookup meta command accept test for meta', () {
      var command = 'plookup:meta:location$alice';
      var handler = ProxyLookupVerbHandler(
          mockKeyStore, mockOutboundClientManager, mockAtCacheManager,
          accessLog: atAccessLog);
      var result = handler.accept(command);
      expect(result, true);
    });

    test('test plookup meta command accept test for all', () {
      var command = 'plookup:all:location$alice';
      var handler = ProxyLookupVerbHandler(
          mockKeyStore, mockOutboundClientManager, mockAtCacheManager,
          accessLog: atAccessLog);
      var result = handler.accept(command);
      expect(result, true);
    });

    test('test plookup key- no atSign', () {
      var command = 'plookup:meta:location';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test plookup with out atSign', () {
      var command = 'plookup:meta:location@';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test plookup with out atSign for al', () {
      var command = 'plookup:all:email@';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test plookup with emoji-invalid syntax', () {
      var command = 'plookup:meta:email🐼';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test plookup key- invalid keyword', () {
      var command = 'lokup:location$alice';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });
  });
}
