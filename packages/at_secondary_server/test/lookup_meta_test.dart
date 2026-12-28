import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/caching/cache_manager.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client_manager.dart';
import 'package:at_secondary/src/enroll/enrollment_manager.dart';
import 'package:at_secondary/src/verb/handler/lookup_verb_handler.dart';
import 'package:test/test.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:at_commons/at_commons.dart';

import 'test_utils.dart';

void main() {
  AtKeyValueStore<String, AtData, AtMetaData?> mockKeyStore =
      MockAtKeyValueStore();
  OutboundClientManager mockOutboundClientManager = MockOutboundClientManager();
  AtCacheManager mockAtCacheManager = MockAtCacheManager();
  EnrollmentManager enMgr = MockEnrollmentManager();

  group('A group of lookup meta verb tests', () {
    test('test lookup meta', () {
      var command = 'lookup:meta:email@colin';
      var paramsMap = getVerbParam(command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], 'colin');
      expect(paramsMap[AtConstants.operation], 'meta');
    });

    test('test lookup all', () {
      var command = 'lookup:all:email@colin';
      var paramsMap = getVerbParam(command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], 'colin');
      expect(paramsMap[AtConstants.operation], 'all');
    });

    test('test lookup data', () {
      var command = 'lookup:email@colin';
      var paramsMap = getVerbParam(command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], 'colin');
      expect(paramsMap[AtConstants.operation], null);
    });

    test('test lookup meta command accept test without operation', () {
      var command = 'lookup:location$alice';
      var handler = LookupVerbHandler(
          mockKeyStore, mockOutboundClientManager, mockAtCacheManager, enMgr,
          accessLog: atAccessLog);
      var result = handler.accept(command);
      expect(result, true);
    });

    test('test lookup meta command accept test for meta', () {
      var command = 'lookup:meta:location$alice';
      var handler = LookupVerbHandler(
          mockKeyStore, mockOutboundClientManager, mockAtCacheManager, enMgr,
          accessLog: atAccessLog);
      var result = handler.accept(command);
      expect(result, true);
    });

    test('test lookup meta command accept test for all', () {
      var command = 'lookup:all:location$alice';
      var handler = LookupVerbHandler(
          mockKeyStore, mockOutboundClientManager, mockAtCacheManager, enMgr,
          accessLog: atAccessLog);
      var result = handler.accept(command);
      expect(result, true);
    });

    test('test lookup key- no atSign', () {
      var command = 'lookup:meta:location';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test lookup with out atSign', () {
      var command = 'lookup:meta:location@';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test lookup with out atSign for al', () {
      var command = 'lookup:all:email@';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test lookup with emoji-invalid syntax', () {
      var command = 'lookup:meta:email🐼';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test lookup key- invalid keyword', () {
      var command = 'lokup:location$alice';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });
  });
}
