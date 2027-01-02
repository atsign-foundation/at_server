import 'dart:collection';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:at_secondary/src/verb/handler/local_lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_meta_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_verb_handler.dart';
import 'package:test/test.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;

import 'test_utils.dart';

void main() {
  setUpAll(() async {
    await verbTestsSetUpAll();
  });

  setUp(() async {
    await verbTestsSetUp();
  });

  tearDown(() async {
    await verbTestsTearDown();
  });

  group('A group of update meta verb regex test', () {
    test('test update meta regex', () {
      var command = 'update:meta:@bob:location@kevin:ttl:123:ttb:124:ttr:125';
      var paramsMap = getVerbParam(command);
      expect(paramsMap[AtConstants.atKey], 'location');
      expect(paramsMap[AtConstants.atSign], 'kevin');
      expect(paramsMap[AtConstants.forAtSign], 'bob');
      expect(paramsMap[AtConstants.ttl], '123');
      expect(paramsMap[AtConstants.ttb], '124');
      expect(paramsMap[AtConstants.ttr], '125');
    });

    test('test update with ttl with no value', () {
      var command = 'update:meta:@bob:location@kevin:ttl:';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test update with no key', () {
      var command = 'update:meta:ttl:123';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });
  });

  group('A group of test cases with hive', () {
    test('test update meta handler processVerb with ttb', () async {
      //Update Verb
      var updateVerbHandler = UpdateVerbHandler(
        keyValueStore,
        statsNotificationService,
        notificationManager,
        alice,
      );
      var updateResponse = Response();
      var updateVerbParams = HashMap<String, String>();
      updateVerbParams.putIfAbsent('atSign', () => alice);
      updateVerbParams.putIfAbsent('forAtSign', () => bob);
      updateVerbParams.putIfAbsent('atKey', () => 'phone');
      updateVerbParams.putIfAbsent('value', () => '99899');

      inboundConnection.metadata.isAuthenticated = true;
      inboundConnection.metadata.authType = AuthType.cram;
      await updateVerbHandler.processVerb(
          updateResponse, updateVerbParams, inboundConnection);

      int ttb = 100; // ttb, in milliseconds
      //Update Meta
      var upMetaHandler = UpdateMetaVerbHandler(
        keyValueStore,
        statsNotificationService,
        notificationManager,
        alice,
      );
      var upMetaR = Response();
      var upMetaParams = HashMap<String, String>();
      upMetaParams.putIfAbsent('atSign', () => alice);
      upMetaParams.putIfAbsent('forAtSign', () => bob);
      upMetaParams.putIfAbsent('atKey', () => 'phone');
      upMetaParams.putIfAbsent('ttb', () => ttb.toString());
      await upMetaHandler.processVerb(upMetaR, upMetaParams, inboundConnection);

      // Look Up verb
      var localLookUpResponse = Response();
      var localLookupVerbHandler = LocalLookupVerbHandler(keyValueStore, enMgr);
      var localLookVerbParam = HashMap<String, String>();
      localLookVerbParam.putIfAbsent('atSign', () => alice);
      localLookVerbParam.putIfAbsent('forAtSign', () => bob);
      localLookVerbParam.putIfAbsent('atKey', () => 'phone');
      await localLookupVerbHandler.processVerb(
          localLookUpResponse, localLookVerbParam, inboundConnection);
      expect(localLookUpResponse.data,
          null); // should be null, as we have not yet reached ttb

      await Future.delayed(Duration(milliseconds: ttb));
      await localLookupVerbHandler.processVerb(
          localLookUpResponse, localLookVerbParam, inboundConnection);
      expect(localLookUpResponse.data, '99899');
    });

    test('test update meta handler processVerb with ttl', () async {
      //Update Verb
      var updateVerbHandler = UpdateVerbHandler(
        keyValueStore,
        statsNotificationService,
        notificationManager,
        alice,
      );
      var updateResponse = Response();
      var updateVerbParams = HashMap<String, String>();
      updateVerbParams.putIfAbsent('atSign', () => alice);
      updateVerbParams.putIfAbsent('forAtSign', () => bob);
      updateVerbParams.putIfAbsent('atKey', () => 'location');
      updateVerbParams.putIfAbsent('value', () => 'hyderabad');
      inboundConnection.metadata.isAuthenticated = true;
      inboundConnection.metadata.authType = AuthType.cram;
      await updateVerbHandler.processVerb(
          updateResponse, updateVerbParams, inboundConnection);

      int ttl = 100; // in milliseconds

      //Update Meta
      var updateMetaVerbHandler = UpdateMetaVerbHandler(
        keyValueStore,
        statsNotificationService,
        notificationManager,
        alice,
      );
      var updateMetaResponse = Response();
      var upMetaParams = HashMap<String, String>();
      upMetaParams.putIfAbsent('atSign', () => alice);
      upMetaParams.putIfAbsent('forAtSign', () => bob);
      upMetaParams.putIfAbsent('atKey', () => 'location');
      upMetaParams.putIfAbsent('ttl', () => ttl.toString());
      inboundConnection.metadata.isAuthenticated = true;
      inboundConnection.metadata.authType = AuthType.cram;
      await updateMetaVerbHandler.processVerb(
          updateMetaResponse, upMetaParams, inboundConnection);

      // Look Up verb
      var localLookUpResponse = Response();
      var localLookupVerbHandler = LocalLookupVerbHandler(keyValueStore, enMgr);
      var localLookVerbParam = HashMap<String, String>();
      localLookVerbParam.putIfAbsent('atSign', () => alice);
      localLookVerbParam.putIfAbsent('forAtSign', () => bob);
      localLookVerbParam.putIfAbsent('atKey', () => 'location');
      await localLookupVerbHandler.processVerb(
          localLookUpResponse, localLookVerbParam, inboundConnection);
      expect(localLookUpResponse.data,
          'hyderabad'); // ttl not yet reached, value will be live

      await Future.delayed(Duration(milliseconds: ttl + 5));
      var localLookUpResponse1 = Response();
      await expectLater(
          localLookupVerbHandler.processVerb(
              localLookUpResponse1, localLookVerbParam, inboundConnection),
          throwsA(isA<KeyNotFoundException>()),
          reason: 'a record whose ttl has passed is answered as one that is '
              'not stored');
    });
  });
}
