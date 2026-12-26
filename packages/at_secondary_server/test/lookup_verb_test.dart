import 'dart:collection';
import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/caching/cache_manager.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client_manager.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:at_secondary/src/verb/handler/batch_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/manager/verb_handler_manager.dart';
import 'package:at_server_spec/at_verb_spec.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;

import 'test_utils.dart';

/// From the Atsign Protocol specification:
/// The `lookup` verb should be used to fetch the value of the key shared by another @sign user. If there is a public and
/// user key with the same name then the result should be based on whether the user is trying to lookup is authenticated or
/// not. If the user is authenticated then the user key has to be returned, otherwise the public key has to be returned.
void main() {
  verbTestsSetUpLogging();

  group('lookup behaviour tests', () {
    /// Test the actual behaviour of the lookup verb handler.
    /// (Syntax tests are covered in the next test group, 'lookup syntax tests')
    ///
    /// We are using the concrete implementation of the AtKeyValueStore in these tests as we
    /// don't need to mock its behaviour.

    late LookupVerbHandler lookupVerbHandler;

    setUpAll(() async {
      await verbTestsSetUpAll();
    });

    setUp(() async {
      await verbTestsSetUp();
      lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
    });

    tearDown(() async {
      await verbTestsTearDown();
    });

    test(
        'alice, to alice server, lookup a key that bob has shared with ttr 10 - verify cache and response',
        () async {
      // some key sharedBy @bob
      var keyName = 'some_key.some_namespace$bob';
      // when $alice caches, the key will be prefixed with 'cached:$alice:'
      var cachedKeyName = 'cached:$alice:$keyName';

      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists(cachedKeyName), false);
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), false);

      inboundConnection.metadata.isAuthenticated =
          true; // owner connection, authenticated
      inboundConnection.metadata.authType = AuthType.cram;

      AtData bobData = createRandomAtData(bob);
      bobData.metaData!.ttr = 10;
      bobData.metaData!.ttb = null;
      bobData.metaData!.ttl = null;
      String bobDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobData,
          key: '$alice:$keyName')!;

      when(() => mockOutboundConnection.write('lookup:all:$keyName\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobDataAsJsonWithKey\n$alice@".codeUnits);
      });

      Map mapSentToClient;

      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);

      // Response should have been cached
      expect(await keyValueStore.exists(cachedKeyName), true);
      // Cached data should be identical to what was sent by @bob
      AtData cachedAtData = (await keyValueStore.get(cachedKeyName))!;
      expect(cachedAtData.data, bobData.data);
      expect(cachedAtData.metaData!.toCommonsMetadata(),
          bobData.metaData!.toCommonsMetadata());
      expect(cachedAtData.key, cachedKeyName);

      // First lookup:all (when it's not in the cache) will have 'key' in the response of e.g.. $alice:foo.bar@bob
      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['data'], bobData.data);
      expect(
          AtMetaData.fromJson(mapSentToClient['metaData']).toCommonsMetadata(),
          bobData.metaData!.toCommonsMetadata());
      expect(mapSentToClient['key'], '$alice:$keyName');

      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists(cachedKeyName), true);
    });

    test(
        '$alice, to $alice server, lookup a key that @bob has shared with ttr 10 - verify publickey was cached',
        () async {
      // some key sharedBy @bob
      var keyName = 'some_key.some_namespace$bob';
      // when $alice caches, the key will be prefixed with 'cached:$alice:'
      var cachedKeyName = 'cached:$alice:$keyName';

      await keyValueStore.remove(keyName);
      await keyValueStore.remove(cachedKeyName);
      await keyValueStore.remove(cachedBobsPublicKeyName);

      AtData bobData = createRandomAtData(bob);
      bobData.metaData!.ttr = 10;
      bobData.metaData!.ttb = null;
      bobData.metaData!.ttl = null;
      String bobDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobData,
          key: '$alice:$keyName')!;

      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists(cachedKeyName), false);
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), false);

      inboundConnection.metadata.isAuthenticated =
          true; // owner connection, authenticated
      inboundConnection.metadata.authType = AuthType.cram;

      when(() => mockOutboundConnection.write('lookup:all:$keyName\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobDataAsJsonWithKey\n$alice@".codeUnits);
      });

      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);

      // *************************************************************
      // In the course of doing the remote lookup, Bob's public key should have been fetched and cached
      //
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), true);
      // Let's remove our cache of Bob's public key because then we can verify that after the next lookup
      // retrieves from cache, there is no need to do a remote lookup and therefore Bob's public key won't have been fetched
      await cacheManager.delete(cachedBobsPublicKeyName);
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), false);
      //
      // *************************************************************
    });

    test(
        '$alice, to $alice server, lookup a key that @bob has shared with ttr 10 - verify fetched from cache',
        () async {
      // some key sharedBy @bob
      var keyName = 'some_key.some_namespace$bob';
      // when $alice caches, the key will be prefixed with 'cached:$alice:'
      var cachedKeyName = 'cached:$alice:$keyName';

      await keyValueStore.remove(keyName);
      await keyValueStore.remove(cachedKeyName);
      await keyValueStore.remove(cachedBobsPublicKeyName);

      AtData bobData = createRandomAtData(bob);
      bobData.metaData!.ttr = 10;
      bobData.metaData!.ttb = null;
      bobData.metaData!.ttl = null;
      String bobDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobData,
          key: '$alice:$keyName')!;

      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists(cachedKeyName), false);
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), false);

      inboundConnection.metadata.isAuthenticated =
          true; // owner connection, authenticated
      inboundConnection.metadata.authType = AuthType.cram;

      when(() => mockOutboundConnection.write('lookup:all:$keyName\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobDataAsJsonWithKey\n$alice@".codeUnits);
      });

      Map mapSentToClient;

      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);

      // *************************************************************
      // In the course of doing the remote lookup, Bob's public key should have been fetched and cached
      //
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), true);
      // Let's remove our cache of Bob's public key because then we can verify that after the next lookup
      // retrieves from cache, there is no need to do a remote lookup and therefore Bob's public key won't have been fetched
      await cacheManager.delete(cachedBobsPublicKeyName);
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), false);
      //
      // *************************************************************

      // Now let's do the lookup again - this time it should be fetched from cache
      // This time the 'key' in the response should have the 'cached:' prefix e.g. cached:$alice:foo.bar@bob
      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);

      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['data'], bobData.data);
      expect(
          AtMetaData.fromJson(mapSentToClient['metaData']).toCommonsMetadata(),
          bobData.metaData!.toCommonsMetadata());
      expect(mapSentToClient['key'], 'cached:$alice:$keyName');

      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists(cachedKeyName), true);
      // We didn't do a remote lookup, so bob's public key should not have been cached
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), false);
    });

    test(
        '$alice, to $alice server, lookup a key that @bob has shared with ttr 10 - verify bypassCache',
        () async {
      // some key sharedBy @bob
      var keyName = 'some_key.some_namespace$bob';
      // when $alice caches, the key will be prefixed with 'cached:$alice:'
      var cachedKeyName = 'cached:$alice:$keyName';

      await keyValueStore.remove(keyName);
      await keyValueStore.remove(cachedKeyName);
      await keyValueStore.remove(cachedBobsPublicKeyName);

      AtData bobData = createRandomAtData(bob);
      bobData.metaData!.ttr = 10;
      bobData.metaData!.ttb = null;
      bobData.metaData!.ttl = null;
      String bobDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobData,
          key: '$alice:$keyName')!;

      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists(cachedKeyName), false);
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), false);

      inboundConnection.metadata.isAuthenticated =
          true; // owner connection, authenticated
      inboundConnection.metadata.authType = AuthType.cram;

      when(() => mockOutboundConnection.write('lookup:all:$keyName\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobDataAsJsonWithKey\n$alice@".codeUnits);
      });

      Map mapSentToClient;

      // Do a first lookup, to populate the cache
      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);

      // Now let's do the lookup again, but setting the bypassCache flag
      // This time the 'key' in the response should NOT have the 'cached:' prefix
      verify(() => mockOutboundConnection.write('lookup:all:$keyName\n'))
          .callCount; // getting the call count will clear the call count
      verifyNever(() => mockOutboundConnection.write('lookup:all:$keyName\n'));
      await lookupVerbHandler.process(
          'lookup:bypassCache:true:all:$keyName', inboundConnection);

      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['data'], bobData.data);
      expect(
          AtMetaData.fromJson(mapSentToClient['metaData']).toCommonsMetadata(),
          bobData.metaData!.toCommonsMetadata());
      expect(mapSentToClient['key'], '$alice:$keyName');

      verify(() => mockOutboundConnection.write('lookup:all:$keyName\n'))
          .called(1);
    });

    test(
        '$alice, to $alice server, lookup a key that @bob has shared with ttr 10 - verify lookup flavours',
        () async {
      // some key sharedBy @bob
      var keyName = 'some_key.some_namespace$bob';
      // when $alice caches, the key will be prefixed with 'cached:$alice:'
      var cachedKeyName = 'cached:$alice:$keyName';

      await keyValueStore.remove(keyName);
      await keyValueStore.remove(cachedKeyName);
      await keyValueStore.remove(cachedBobsPublicKeyName);

      AtData bobData = createRandomAtData(bob);
      bobData.metaData!.ttr = 10;
      bobData.metaData!.ttb = null;
      bobData.metaData!.ttl = null;
      String bobDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobData,
          key: '$alice:$keyName')!;

      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists(cachedKeyName), false);
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), false);

      inboundConnection.metadata.isAuthenticated =
          true; // owner connection, authenticated
      inboundConnection.metadata.authType = AuthType.cram;

      when(() => mockOutboundConnection.write('lookup:all:$keyName\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobDataAsJsonWithKey\n$alice@".codeUnits);
      });

      Map mapSentToClient;

      // Now let's test the other flavours of lookup (just data, just metadata)
      // First - just the data
      // (a) when doing remote lookup
      await cacheManager.delete(cachedKeyName);
      expect(await keyValueStore.exists(cachedKeyName), false);
      await lookupVerbHandler.process('lookup:$keyName', inboundConnection);
      expect(
          inboundConnection.lastWrittenData!, 'data:${bobData.data}\n$alice@');
      // (b) and when it's been cached
      expect(await keyValueStore.exists(cachedKeyName), true);
      await lookupVerbHandler.process('lookup:$keyName', inboundConnection);
      expect(
          inboundConnection.lastWrittenData!, 'data:${bobData.data}\n$alice@');

      // Second - just the metaData
      // (a) when doing remote lookup
      await cacheManager.delete(cachedKeyName);
      expect(await keyValueStore.exists(cachedKeyName), false);
      await lookupVerbHandler.process(
          'lookup:meta:$keyName', inboundConnection);
      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(AtMetaData.fromJson(mapSentToClient).toCommonsMetadata(),
          bobData.metaData!.toCommonsMetadata());
      // (b) and when it's been cached
      expect(await keyValueStore.exists(cachedKeyName), true);
      await lookupVerbHandler.process(
          'lookup:meta:$keyName', inboundConnection);
      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(AtMetaData.fromJson(mapSentToClient).toCommonsMetadata(),
          bobData.metaData!.toCommonsMetadata());
    });

    test(
        '$alice, to $alice server, lookup a key that @bob has shared with ttr null or zero',
        () async {
      // some key sharedBy @bob
      var keyName = 'some_key.some_namespace$bob';
      // if $alice caches, the key would be prefixed with 'cached:$alice:'
      var cachedKeyName = 'cached:$alice:$keyName';

      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists(cachedKeyName), false);

      AtData bobData = createRandomAtData(bob);
      bobData.metaData!.ttr = null;
      bobData.metaData!.ttb = null;
      bobData.metaData!.ttl = null;
      String bobDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobData,
          key: '$alice:$keyName')!;

      inboundConnection.metaData.isAuthenticated =
          true; // owner connection, authenticated
      inboundConnection.metaData.authType = AuthType.cram;

      when(() => mockOutboundConnection.write('lookup:all:$keyName\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobDataAsJsonWithKey\n$alice@".codeUnits);
      });
      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);

      // Response should not have been cached
      expect(await keyValueStore.exists(cachedKeyName), false);
      expect(await keyValueStore.exists(keyName), false);

      Map mapSentToClient;
      // When returned from remote lookup, the 'key' in the response should be e.g.. $alice:foo.bar@bob
      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['data'], bobData.data);
      expect(
          AtMetaData.fromJson(mapSentToClient['metaData']).toCommonsMetadata(),
          bobData.metaData!.toCommonsMetadata());
      expect(mapSentToClient['key'], '$alice:$keyName');
    });

    test('$alice, to $alice server, lookup a key that does not exist',
        () async {
      // some key sharedBy @bob
      var keyName = 'some_key.some_namespace$bob';

      inboundConnection.metaData.isAuthenticated =
          true; // owner connection, authenticated
      inboundConnection.metaData.authType = AuthType.cram;

      when(() => mockOutboundConnection.write('lookup:all:$keyName\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn(
            'error:{"errorCode":"AT0015","errorDescription":"$keyName does not exist"}\n$alice@'
                .codeUnits);
      });
      await expectLater(
          lookupVerbHandler.process('lookup:all:$keyName', inboundConnection),
          throwsA(isA<KeyNotFoundException>()));
    });

    test(
        '@bob, via pol connection to $alice server, lookup a key that $alice has shared',
        () async {
      // some key sharedBy $alice
      var keyName = 'some_key.some_namespace$alice';

      AtData aliceData = createRandomAtData(alice);
      aliceData.metaData!.ttr = null;
      aliceData.metaData!.ttb = null;
      aliceData.metaData!.ttl = null;

      await keyValueStore.put('$bob:$keyName', aliceData);
      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists('$bob:$keyName'), true);

      inboundConnection.metaData.isPolAuthenticated =
          true; // connection from @bob atServer to $alice atServer, polAuthenticated
      inboundConnection.metadata.self = false;
      inboundConnection.metadata.from = true;
      inboundConnection.metadata.fromAtSign = bob;

      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);

      Map mapSentToClient;
      // When returned from remote lookup, the 'key' in the response should be e.g.. $alice:foo.bar@bob
      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['data'], aliceData.data);
      expect(
          AtMetaData.fromJson(mapSentToClient['metaData']).toCommonsMetadata(),
          aliceData.metaData!.toCommonsMetadata());
      expect(mapSentToClient['key'], '$bob:$keyName');
    });

    test(
        '@bob, via pol connection to $alice server, lookup a key that does not exist',
        () async {
      // some key sharedBy $alice
      var keyName = 'some_key.some_namespace$alice';

      inboundConnection.metadata.isPolAuthenticated =
          true; // connection from @bob atServer to $alice atServer, polAuthenticated
      inboundConnection.metadata.self = false;
      inboundConnection.metadata.from = true;
      inboundConnection.metadata.fromAtSign = bob;

      await expectLater(
          lookupVerbHandler.process('lookup:all:$keyName', inboundConnection),
          throwsA(isA<KeyNotFoundException>()));
    });

    test(
        'unauthenticated client to $alice server lookup a key owned by $alice that exists and is public',
        () async {
      // some key sharedBy $alice
      var keyName = 'firstname.wavi$alice';

      AtData aliceData = createRandomAtData(alice);
      aliceData.data = 'Alice';
      aliceData.metaData!.ttr = 0;
      aliceData.metaData!.ttb = 0;
      aliceData.metaData!.ttl = 0;

      await keyValueStore.put('public:$keyName', aliceData);
      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists('public:$keyName'), true);

      expect(inboundConnection.metadata.isAuthenticated, false);
      expect(inboundConnection.metadata.isPolAuthenticated, false);
      expect(inboundConnection.metadata.fromAtSign, null);

      // public: is always prepended, even if it's been supplied. So, when it is
      // supplied, the search will be for e.g. public:public:foo.bar$alice
      // So let's just assert that this will throw a KeyNotFoundException
      await expectLater(
          lookupVerbHandler.process(
              'lookup:all:public:$keyName', inboundConnection),
          throwsA(isA<KeyNotFoundException>()));

      // But looking it up is fine when we don't provide sharedWith in the lookup command
      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);

      Map mapSentToClient;
      // When returned from remote lookup, the 'key' in the response should be e.g.. $alice:foo.bar@bob
      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['data'], aliceData.data);
      expect(mapSentToClient['data'], 'Alice');
      expect(
          AtMetaData.fromJson(mapSentToClient['metaData']).toCommonsMetadata(),
          aliceData.metaData!.toCommonsMetadata());
      expect(mapSentToClient['key'], 'public:$keyName');
    });

    test(
        'unauthenticated client to $alice server lookup a key owned by $alice that exists and is not public',
        () async {
      // some key owned by $alice
      var keyName = 'some_key.some_namespace$alice';

      AtData aliceData = createRandomAtData(alice);
      aliceData.metaData!.ttr = 0;
      aliceData.metaData!.ttb = 0;
      aliceData.metaData!.ttl = 0;

      await keyValueStore.put(keyName, aliceData);
      expect(await keyValueStore.exists(keyName), true);

      expect(inboundConnection.metadata.isAuthenticated, false);
      expect(inboundConnection.metadata.isPolAuthenticated, false);
      expect(inboundConnection.metadata.fromAtSign, null);

      await expectLater(
          lookupVerbHandler.process('lookup:all:$keyName', inboundConnection),
          throwsA(isA<KeyNotFoundException>()));
    });
  });

  group('lookup syntax tests', () {
    AtKeyValueStore<String, AtData, AtMetaData?> mockKeyStore =
        MockAtKeyValueStore();
    OutboundClientManager mockOutboundClientManager =
        MockOutboundClientManager();
    AtCacheManager mockAtCacheManager = MockAtCacheManager();

    test('test lookup key-value', () {
      var verb = Lookup();
      var command = 'lookup:email@colin';
      var regex = verb.syntax();
      var paramsMap = getVerbParam(regex, command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], 'colin');
    });

    test('test lookup getVerb', () {
      var handler = LookupVerbHandler(
          mockKeyStore, mockOutboundClientManager, mockAtCacheManager, enMgr,
          accessLog: atAccessLog);
      var verb = handler.getVerb();
      expect(verb is Lookup, true);
    });

    test('test lookup command accept test', () {
      var command = 'lookup:location$alice';
      var handler = LookupVerbHandler(
          mockKeyStore, mockOutboundClientManager, mockAtCacheManager, enMgr,
          accessLog: atAccessLog);
      var result = handler.accept(command);
      expect(result, true);
    });

    test('test lookup key- no atSign', () {
      var verb = Lookup();
      var command = 'lookup:location';
      var regex = verb.syntax();
      expect(
          () => getVerbParam(regex, command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test lookup key- invalid atsign', () {
      var verb = Lookup();
      var command = 'lookup:location$alice@';
      var regex = verb.syntax();
      expect(
          () => getVerbParam(regex, command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test lookup with emoji', () {
      var verb = Lookup();
      var command = 'lookup:email@🐼';
      var regex = verb.syntax();
      var paramsMap = getVerbParam(regex, command);
      expect(paramsMap[AtConstants.atKey], 'email');
      expect(paramsMap[AtConstants.atSign], '🐼');
    });

    test('test lookup with emoji-invalid syntax', () {
      var verb = Lookup();
      var command = 'lookup:email🐼';
      var regex = verb.syntax();
      expect(
          () => getVerbParam(regex, command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });

    test('test lookup key- invalid keyword', () {
      var verb = Lookup();
      var command = 'lokup:location$alice';
      var regex = verb.syntax();
      expect(
          () => getVerbParam(regex, command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });
  });

  group('A group of tests related to APKAM enrollment', () {
    setUpAll(() async {
      await verbTestsSetUpAll();
    });
    setUp(() async {
      await verbTestsSetUp();
    });

    test('when enrollment namespace *:r, $alice lookup a key shared by bob',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      String enrollmentId = Uuid().v4();
      inboundConnection.metadata.enrollmentId = enrollmentId;
      inboundConnection.metadata.authType = AuthType.apkam;
      final enrollJson = {
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'*': 'r'},
        'apkamPublicKey': 'testPublicKeyValue',
        'requestType': 'newEnrollment',
        'approval': {'state': 'approved'}
      };
      var enrollmentKey = '$enrollmentId.new.enrollments.__manage$alice';
      await keyValueStore.put(
          enrollmentKey, AtData()..data = jsonEncode(enrollJson));

      // Wavi key
      String waviKey = 'some_key.wavi$bob';
      AtData bobWaviData = createRandomAtData(bob);
      bobWaviData.metaData!.ttr = 100;
      bobWaviData.metaData!.ttb = null;
      bobWaviData.metaData!.ttl = null;
      String bobWaviDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobWaviData,
          key: '$alice:$waviKey')!;

      // Buzz key
      String buzzKey = 'some_key.buzz$bob';
      AtData bobBuzzData = createRandomAtData(bob);
      bobBuzzData.metaData!.ttr = 100;
      bobBuzzData.metaData!.ttb = null;
      bobBuzzData.metaData!.ttl = null;
      String bobBuzzDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobBuzzData,
          key: '$alice:$buzzKey')!;

      when(() => mockOutboundConnection.write('lookup:all:$waviKey\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobWaviDataAsJsonWithKey\n$alice@".codeUnits);
      });

      when(() => mockOutboundConnection.write('lookup:all:$buzzKey\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobBuzzDataAsJsonWithKey\n$alice@".codeUnits);
      });

      Map mapSentToClient;

      LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      await lookupVerbHandler.process('lookup:all:$waviKey', inboundConnection);
      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['data'], bobWaviData.data);

      lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      await lookupVerbHandler.process('lookup:all:$buzzKey', inboundConnection);
      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['data'], bobBuzzData.data);
    });

    test(
        'when enrollment namespace is authorized, $alice lookup a key shared by bob - cached key does not exist',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      String enrollmentId = Uuid().v4();
      inboundConnection.metadata.enrollmentId = enrollmentId;
      inboundConnection.metadata.authType = AuthType.apkam;
      final enrollJson = {
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'wavi': 'r'},
        'apkamPublicKey': 'testPublicKeyValue',
        'requestType': 'newEnrollment',
        'approval': {'state': 'approved'}
      };
      var keyName = '$enrollmentId.new.enrollments.__manage$alice';
      await keyValueStore.put(keyName, AtData()..data = jsonEncode(enrollJson));

      // some key sharedBy @bob
      keyName = 'some_key.wavi$bob';
      // when $alice caches, the key will be prefixed with 'cached:$alice:'
      var cachedKeyName = 'cached:$alice:$keyName';

      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists(cachedKeyName), false);
      expect(await keyValueStore.exists(cachedBobsPublicKeyName), false);

      AtData bobData = createRandomAtData(bob);
      bobData.metaData!.ttr = 10;
      bobData.metaData!.ttb = null;
      bobData.metaData!.ttl = null;
      String bobDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobData,
          key: '$alice:$keyName')!;

      when(() => mockOutboundConnection.write('lookup:all:$keyName\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobDataAsJsonWithKey\n$alice@".codeUnits);
      });

      Map mapSentToClient;

      LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);

      // Response should have been cached
      expect(await keyValueStore.exists(cachedKeyName), true);
      // Cached data should be identical to what was sent by @bob
      AtData cachedAtData = (await keyValueStore.get(cachedKeyName))!;
      expect(cachedAtData.data, bobData.data);
      expect(cachedAtData.metaData!.toCommonsMetadata(),
          bobData.metaData!.toCommonsMetadata());
      expect(cachedAtData.key, cachedKeyName);

      // First lookup:all (when it's not in the cache) will have 'key' in the response of e.g.. $alice:foo.bar@bob
      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['data'], bobData.data);
      expect(
          AtMetaData.fromJson(mapSentToClient['metaData']).toCommonsMetadata(),
          bobData.metaData!.toCommonsMetadata());
      expect(mapSentToClient['key'], '$alice:$keyName');

      expect(await keyValueStore.exists(keyName), false);
      expect(await keyValueStore.exists(cachedKeyName), true);
    });

    test(
        'when enrollment namespace is authorized, $alice lookup a key shared by bob - cached key exists on alice secondary',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      String enrollmentId = Uuid().v4();
      inboundConnection.metadata.enrollmentId = enrollmentId;
      inboundConnection.metadata.authType = AuthType.apkam;
      final enrollJson = {
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'wavi': 'r'},
        'apkamPublicKey': 'testPublicKeyValue',
        'requestType': 'newEnrollment',
        'approval': {'state': 'approved'}
      };
      var keyName = '$enrollmentId.new.enrollments.__manage$alice';
      await keyValueStore.put(keyName, AtData()..data = jsonEncode(enrollJson));

      // some key sharedBy @bob
      keyName = 'some_key.wavi$bob';
      // when $alice caches, the key will be prefixed with 'cached:$alice:'
      var cachedKeyName = 'cached:$alice:$keyName';
      AtData bobData = AtData()
        ..data = 'cached_key_value'
        ..metaData = (AtMetaData()..ttr = 10000);
      // Insert a cached key
      await keyValueStore.put(cachedKeyName, bobData);

      LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);

      var mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['key'], 'cached:$alice:$keyName');
      expect(mapSentToClient['data'], bobData.data);
      expect(
          AtMetaData.fromJson(mapSentToClient['metaData']).toCommonsMetadata(),
          bobData.metaData!.toCommonsMetadata());
    });

    test('when enrollment namespace is authorized, $alice lookup a self key',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      String enrollmentId = Uuid().v4();
      inboundConnection.metadata.enrollmentId = enrollmentId;
      inboundConnection.metadata.authType = AuthType.apkam;
      final enrollJson = {
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'wavi': 'r'},
        'apkamPublicKey': 'testPublicKeyValue',
        'requestType': 'newEnrollment',
        'approval': {'state': 'approved'}
      };
      var keyName = '$enrollmentId.new.enrollments.__manage$alice';
      await keyValueStore.put(keyName, AtData()..data = jsonEncode(enrollJson));

      // Self key stored by alice
      keyName = 'some_key.wavi$alice';
      AtData aliceData = createRandomAtData(alice);
      // Insert a key
      await keyValueStore.put('$alice:$keyName', aliceData);

      LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      await lookupVerbHandler.process('lookup:all:$keyName', inboundConnection);
      var mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(aliceData.data, mapSentToClient['data']);
    });

    test(
        'A test to verify enrollment namespace not authorized throws exception when $alice lookup a self key',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      String enrollmentId = Uuid().v4();
      inboundConnection.metadata.enrollmentId = enrollmentId;
      inboundConnection.metadata.authType = AuthType.apkam;
      final enrollJson = {
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'wavi': 'r'},
        'apkamPublicKey': 'testPublicKeyValue',
        'requestType': 'newEnrollment',
        'approval': {'state': 'approved'}
      };
      var keyName = '$enrollmentId.new.enrollments.__manage$alice';
      await keyValueStore.put(keyName, AtData()..data = jsonEncode(enrollJson));

      // Self key stored by alice
      keyName = 'some_key.buzz$alice';
      AtData aliceData = createRandomAtData(alice);
      // Insert a key
      await keyValueStore.put('$alice:$keyName', aliceData);

      LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      expect(
          () async => await lookupVerbHandler.process(
              'lookup:all:$keyName', inboundConnection),
          throwsA(predicate((e) =>
              e is UnAuthorizedException &&
              e.message ==
                  'Connection with enrollment ID $enrollmentId is not authorized to lookup key: $alice:some_key.buzz$alice')));
    });

    test(
        'A test to verify enrollment namespace is not authorized, $alice lookup a key shared by bob',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      String enrollmentId = Uuid().v4();
      inboundConnection.metadata.enrollmentId = enrollmentId;
      inboundConnection.metadata.authType = AuthType.apkam;
      final enrollJson = {
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'wavi': 'r'},
        'apkamPublicKey': 'testPublicKeyValue',
        'requestType': 'newEnrollment',
        'approval': {'state': 'approved'}
      };
      var keyName = '$enrollmentId.new.enrollments.__manage$alice';
      await keyValueStore.put(keyName, AtData()..data = jsonEncode(enrollJson));

      // some key sharedBy @bob
      keyName = 'some_key.buzz$bob';

      LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      expect(
          () async => await lookupVerbHandler.process(
              'lookup:all:$keyName', inboundConnection),
          throwsA(predicate((e) =>
              e is UnAuthorizedException &&
              e.message ==
                  'Connection with enrollment ID $enrollmentId is not authorized to lookup key: $alice:some_key.buzz@bob')));
    });

    test(
        'A test to verify read access is allowed if key is $alice:shared_key@bob',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      inboundConnection.metadata.authType = AuthType.cram;
      String sharedKeyForThem = 'shared_key$bob';
      AtData bobAtData = createRandomAtData(bob)..metaData!.ttr = 100;
      String bobAtDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobAtData,
          key: '$alice:$sharedKeyForThem')!;

      when(() => mockOutboundConnection.write('lookup:all:$sharedKeyForThem\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobAtDataAsJsonWithKey\n$alice@".codeUnits);
      });

      LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      String lookupCommand = 'lookup:all:$sharedKeyForThem';
      expect(
          await lookupVerbHandler.isAuthorized(inboundConnection.metadata,
              atKey: sharedKeyForThem),
          true);

      var verbResponse = await lookupVerbHandler.processInternal(
          lookupCommand, inboundConnection);
      Map<String, dynamic> jsonDecodedResponseData =
          jsonDecode(verbResponse.data!);
      expect(jsonDecodedResponseData['data'], bobAtData.data);
    });
    test(
        'A test to verify read access is allowed if key is shared_key.alice@bob',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      inboundConnection.metadata.authType = AuthType.cram;
      String sharedKeyForMe = 'shared_key.alice$bob';

      LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      expect(
          await lookupVerbHandler.isAuthorized(inboundConnection.metadata,
              atKey: sharedKeyForMe),
          true);
    });

    test(
        'A test to verify read access is allowed on a reserved key for an enrollment with a specific namespace access',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      String enrollmentId = Uuid().v4();
      inboundConnection.metadata.enrollmentId = enrollmentId;
      inboundConnection.metadata.authType = AuthType.apkam;
      inboundConnection.metadata.fromAtSign = alice;
      final enrollJson = {
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'wavi': 'rw'},
        'apkamPublicKey': 'testPublicKeyValue',
        'requestType': 'newEnrollment',
        'approval': {'state': 'approved'}
      };

      var keyName = '$enrollmentId.new.enrollments.__manage$alice';
      await keyValueStore.put(keyName, AtData()..data = jsonEncode(enrollJson));

      String reservedKey = 'shared_key$bob';
      AtData bobAtData = createRandomAtData(bob)..metaData!.ttr = 100;
      String bobWaviDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobAtData,
          key: '$alice:$reservedKey')!;

      when(() => mockOutboundConnection.write('lookup:all:$reservedKey\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobWaviDataAsJsonWithKey\n$alice@".codeUnits);
      });

      LookupVerbHandler lookupVerb = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      String lookupCommand = 'lookup:all:$reservedKey';
      expect(
          await lookupVerb.isAuthorized(inboundConnection.metadata,
              atKey: '$alice:$reservedKey'),
          true);

      Response verbResponse =
          await lookupVerb.processInternal(lookupCommand, inboundConnection);
      Map<String, dynamic> jsonDecodedVerbResponse =
          jsonDecode(verbResponse.data!);
      expect(jsonDecodedVerbResponse['data'], bobAtData.data);
    });

    test(
        'A test to verify read access is allowed on a key without a namespace for an enrollment with * namespace access',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      String enrollmentId = Uuid().v4();
      inboundConnection.metadata.enrollmentId = enrollmentId;
      inboundConnection.metadata.authType = AuthType.apkam;
      final enrollJson = {
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'*': 'rw'},
        'apkamPublicKey': 'testPublicKeyValue',
        'requestType': 'newEnrollment',
        'approval': {'state': 'approved'}
      };

      var keyName = '$enrollmentId.new.enrollments.__manage$alice';
      await keyValueStore.put(keyName, AtData()..data = jsonEncode(enrollJson));

      String testKey = 'test_key_no_namespace$alice';
      AtData aliceWaviData = createRandomAtData(alice)..metaData!.ttr = 100;
      await keyValueStore.put('$alice:$testKey', aliceWaviData);

      LookupVerbHandler lookupVerb = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      String lookupCommand = 'lookup:all:$testKey';

      expect(
          await lookupVerb.isAuthorized(inboundConnection.metadata,
              atKey: testKey),
          true);

      Response verbResponse =
          await lookupVerb.processInternal(lookupCommand, inboundConnection);
      Map<String, dynamic> jsonDecodedVerbResponse =
          jsonDecode(verbResponse.data!);
      expect(jsonDecodedVerbResponse['data'], aliceWaviData.data);
    });

    test(
        'A test to verify read access is denied to a key without a namespace for an enrollment with specific namespace access',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      String enrollmentId = Uuid().v4();
      inboundConnection.metadata.enrollmentId = enrollmentId;
      inboundConnection.metadata.authType = AuthType.apkam;
      final enrollJson = {
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'wavi': 'rw'},
        'apkamPublicKey': 'testPublicKeyValue',
        'requestType': 'newEnrollment',
        'approval': {'state': 'approved'}
      };
      var keyName = '$enrollmentId.new.enrollments.__manage$alice';
      await keyValueStore.put(keyName, AtData()..data = jsonEncode(enrollJson));

      String testKey = 'test_key_no_namespace_1$alice';

      LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      String lookupCommand = 'lookup:all:$testKey';
      expect(
          await lookupVerbHandler.isAuthorized(inboundConnection.metadata,
              atKey: testKey),
          false);
      expect(
          () async => await lookupVerbHandler.processInternal(
              lookupCommand, inboundConnection),
          throwsA(predicate((e) =>
              e is UnAuthorizedException &&
              e.message ==
                  'Connection with enrollment ID $enrollmentId is not authorized to lookup key: $alice:test_key_no_namespace_1$alice')));
    });
    tearDown(() async => await verbTestsTearDown());
  });

  group(
      'A of tests to verify lookup a key when enrollment is pending/revoke/denied state throws exception',
      () {
    setUpAll(() async {
      await verbTestsSetUpAll();
    });
    setUp(() async {
      await verbTestsSetUp();
    });
    Response response = Response();
    String enrollmentId;
    List operationList = ['pending', 'revoked', 'denied'];

    for (var operation in operationList) {
      test(
          'A test to verify when enrollment is $operation throws exception on a key lookup',
          () async {
        inboundConnection.metadata.isAuthenticated = true;
        enrollmentId = Uuid().v4();
        inboundConnection.metadata.enrollmentId = enrollmentId;
        inboundConnection.metadata.authType = AuthType.apkam;
        final enrollJson = {
          'sessionId': '123',
          'appName': 'wavi',
          'deviceName': 'pixel',
          'namespaces': {'wavi': 'rw'},
          'apkamPublicKey': 'testPublicKeyValue',
          'requestType': 'newEnrollment',
          'approval': {'state': operation}
        };
        await keyValueStore.put('$enrollmentId.new.enrollments.__manage$alice',
            AtData()..data = jsonEncode(enrollJson));
        inboundConnection.metadata.enrollmentId = enrollmentId;
        inboundConnection.metadata.authType = AuthType.apkam;
        String llookupCommand = 'lookup:dummykey.wavi$bob';
        HashMap<String, String?> lookupVerbParams =
            getVerbParam(VerbSyntax.lookup, llookupCommand);
        LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
            keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
            accessLog: atAccessLog);
        expect(
            () async => await lookupVerbHandler.processVerb(
                response, lookupVerbParams, inboundConnection),
            throwsA(predicate((dynamic e) =>
                e is UnAuthorizedException &&
                e.message ==
                    'Connection with enrollment ID $enrollmentId is not authorized to lookup key: $alice:dummykey.wavi@bob')));
      });
    }
  });

  group('A group of tests to verify lookup of reserved keys', () {
    setUpAll(() async {
      await verbTestsSetUpAll();
    });
    setUp(() async {
      await verbTestsSetUp();
    });
    test(
        'A test to verify shared key is fetched when connection authenticated via APKAM',
        () async {
      inboundConnection.metadata.isAuthenticated = true;
      String enrollmentId = Uuid().v4();
      inboundConnection.metadata.enrollmentId = enrollmentId;
      inboundConnection.metadata.authType = AuthType.apkam;
      final enrollJson = {
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'*': 'r'},
        'apkamPublicKey': 'testPublicKeyValue',
        'requestType': 'newEnrollment',
        'approval': {'state': 'approved'}
      };
      var enrollmentKey = '$enrollmentId.new.enrollments.__manage$alice';
      await keyValueStore.put(
          enrollmentKey, AtData()..data = jsonEncode(enrollJson));

      String sharedKey = 'shared_key$bob';
      AtData bobWaviData = createRandomAtData(bob);
      bobWaviData.metaData!.ttr = 100;
      bobWaviData.metaData!.ttb = null;
      bobWaviData.metaData!.ttl = null;
      String bobWaviDataAsJsonWithKey = SecondaryUtil.prepareResponseData(
          'all', bobWaviData,
          key: '$alice:$sharedKey')!;

      when(() => mockOutboundConnection.write('lookup:all:$sharedKey\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn("data:$bobWaviDataAsJsonWithKey\n$alice@".codeUnits);
      });

      Map mapSentToClient;

      LookupVerbHandler lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      await lookupVerbHandler.process(
          'lookup:all:$sharedKey', inboundConnection);
      mapSentToClient = decodeResponse(inboundConnection.lastWrittenData!);
      expect(mapSentToClient['data'], bobWaviData.data);
    });
    tearDown(() async => await verbTestsTearDown());
  });

  /// Catalogue: features/lookup/pol_lookup_owner.feature
  group('Given a connection that has proved itself as @chuck by pol', () {
    late LookupVerbHandler lookupVerbHandler;
    late _ClosableConnection connection;
    final Atsign chuck = '@chuck'.toAtsign();

    setUpAll(() async {
      await verbTestsSetUpAll();
    });

    setUp(() async {
      await verbTestsSetUp();
      lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      connection = _ClosableConnection();
      connection.metadata
        ..isPolAuthenticated = true
        ..from = true
        ..fromAtSign = chuck;
    });

    tearDown(() async => await verbTestsTearDown());

    for (final String lookup in [
      'lookup:public:phone.wavi$bob',
      'lookup:phone.wavi$bob',
    ]) {
      test('when it sends $lookup, then it is refused with AT0009 and closed',
          () async {
        // NOTE held where a read of phone.wavi@bob would find it; the
        // keystore holds no record a read of public:phone.wavi@bob could find.
        await keyValueStore.put(
            '$chuck:phone.wavi$bob', AtData()..data = 'held');

        await lookupVerbHandler.process(lookup, connection);

        expect(
            connection.lastWrittenData,
            startsWith("error:AT0009:Lookup from @chuck may read only @alice's "
                "keys, not @bob's"));
        expect(connection.closed, isTrue);
      });
    }

    test(
        'when it sends lookup:phone.wavi@alice for a key @alice shared with '
        'it, then it gets the value', () async {
      await keyValueStore.put(
          '$chuck:phone.wavi$alice', AtData()..data = '+44 1234');

      await lookupVerbHandler.process('lookup:phone.wavi$alice', connection);

      expect(connection.lastWrittenData, startsWith('data:+44 1234'));
      expect(connection.closed, isFalse);
    });

    test(
        'when it sends a lookup naming @alice in capitals, then it is answered '
        'as @alice', () async {
      await keyValueStore.put(
          '$chuck:phone.wavi$alice', AtData()..data = '+44 1234');

      await lookupVerbHandler.process('lookup:phone.wavi@ALICE', connection);

      expect(connection.lastWrittenData, startsWith('data:+44 1234'));
      expect(connection.closed, isFalse);
    });

    for (final (String lookup, String named) in [
      ('lookup:public:phone.wavi$alice', 'public:phone.wavi$alice'),
      ('lookup:@carol:phone.wavi$alice', '@carol:phone.wavi$alice'),
      ('lookup:@chuck:phone.wavi$alice', '@chuck:phone.wavi$alice'),
      ('lookup:all:public:phone.wavi$alice', 'public:phone.wavi$alice'),
    ]) {
      test('when it sends $lookup, then it is refused with AT0009 and closed',
          () async {
        // NOTE every record the scoped name could mean is held, so the
        // refusal is not an absence.
        await keyValueStore.put(
            'public:phone.wavi$alice', AtData()..data = 'public');
        await keyValueStore.put(
            '@carol:phone.wavi$alice', AtData()..data = 'carol');
        await keyValueStore.put(
            '$chuck:phone.wavi$alice', AtData()..data = 'chuck');

        await lookupVerbHandler.process(lookup, connection);

        expect(
            connection.lastWrittenData,
            startsWith('error:AT0009:Lookup from @chuck may name the key only '
                'as phone.wavi@alice, not $named\n'));
        expect(connection.closed, isTrue);
      });
    }

    test(
        'when it sends lookup:all:phone.wavi@alice, then it gets the value and '
        'metadata', () async {
      await keyValueStore.put(
          '$chuck:phone.wavi$alice', AtData()..data = '+44 1234');

      await lookupVerbHandler.process(
          'lookup:all:phone.wavi$alice', connection);

      final Map answer = decodeResponse(connection.lastWrittenData!);
      expect(answer['data'], '+44 1234');
      expect(answer['metaData'], isA<Map>());
      expect(connection.closed, isFalse);
    });
  });

  /// Catalogue: features/lookup/client_lookup_scope.feature
  group('Given a client authenticated as @alice', () {
    late LookupVerbHandler lookupVerbHandler;
    late _ClosableConnection connection;

    setUpAll(() async {
      await verbTestsSetUpAll();
    });

    setUp(() async {
      await verbTestsSetUp();
      lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
      connection = _ClosableConnection();
      connection.metadata
        ..isAuthenticated = true
        ..authType = AuthType.cram;
    });

    tearDown(() async => await verbTestsTearDown());

    for (final (String lookup, String named) in [
      ('lookup:public:phone.wavi$bob', 'public:phone.wavi$bob'),
      ('lookup:@carol:phone.wavi$bob', '@carol:phone.wavi$bob'),
      ('lookup:all:public:phone.wavi$bob', 'public:phone.wavi$bob'),
    ]) {
      test(
          'when it sends $lookup, then it is refused with AT0009 and nothing '
          "is sent to @bob's atServer", () async {
        await expectLater(
            lookupVerbHandler.process(lookup, connection),
            throwsA(isA<UnAuthorizedException>().having(
                (e) => e.message,
                'message',
                'Lookup from @alice may name the key only as phone.wavi@bob, '
                    'not $named')));
        verifyNever(() => mockOutboundClientManager.getClient(any(), any(),
            handshakeRequired: any(named: 'handshakeRequired')));
      });
    }

    test(
        'when it sends lookup:@carol:public:phone.wavi@bob, then the refusal '
        'names the key after its last scope', () async {
      await expectLater(
          lookupVerbHandler.process(
              'lookup:@carol:public:phone.wavi$bob', connection),
          throwsA(isA<UnAuthorizedException>().having(
              (e) => e.message,
              'message',
              'Lookup from @alice may name the key only as phone.wavi@bob, '
                  'not @carol:public:phone.wavi@bob')));
    });

    test(
        'when a batch carries lookup:public:phone.wavi@bob, then that entry '
        "is refused with AT0009 and nothing is sent to @bob's atServer",
        () async {
      final BatchVerbHandler batchHandler = BatchVerbHandler(
          keyValueStore,
          DefaultVerbHandlerManager(
              keyValueStore,
              mockOutboundClientManager,
              cacheManager,
              statsNotificationService,
              notificationManager,
              enMgr,
              alice,
              commitLog: atCommitLog,
              accessLog: atAccessLog,
              secondaryAddressFinder: RefusingSecondaryAddressFinder()));

      final Response response = await batchHandler.processInternal(
          'batch:${jsonEncode([
                {'id': 1, 'command': 'lookup:public:phone.wavi$bob'}
              ])}',
          connection);

      final List entries = jsonDecode(response.data!);
      expect(entries.single['response']['error_code'], 'AT0009');
      verifyNever(() => mockOutboundClientManager.getClient(any(), any(),
          handshakeRequired: any(named: 'handshakeRequired')));
    });

    test(
        'when a revoked enrollment sends lookup:public:phone.wavi@bob, then '
        'it is answered AT0027 and closed', () async {
      final String enrollmentId = Uuid().v4();
      await keyValueStore.put(
          '$enrollmentId.new.enrollments.__manage$alice',
          AtData()
            ..data = jsonEncode({
              'sessionId': '123',
              'appName': 'wavi',
              'deviceName': 'pixel',
              'namespaces': {'*': 'r'},
              'apkamPublicKey': 'testPublicKeyValue',
              'requestType': 'newEnrollment',
              'approval': {'state': 'revoked'}
            }));
      connection.metadata
        ..authType = AuthType.apkam
        ..enrollmentId = enrollmentId;

      await lookupVerbHandler.process(
          'lookup:public:phone.wavi$bob', connection);

      expect(connection.lastWrittenData, startsWith('error:AT0027'));
      expect(connection.closed, isTrue);
      verifyNever(() => mockOutboundClientManager.getClient(any(), any(),
          handshakeRequired: any(named: 'handshakeRequired')));
    });

    test(
        'when it sends lookup:phone.wavi@bob, then @bob\'s atServer is asked '
        'for lookup:all:phone.wavi@bob and the client gets the value',
        () async {
      final AtData bobsRecord = createRandomAtData(bob)..data = '+44 5678';
      final String asBobAnswers = SecondaryUtil.prepareResponseData(
          'all', bobsRecord,
          key: '$alice:phone.wavi$bob')!;
      when(() => mockOutboundConnection.write('lookup:all:phone.wavi$bob\n'))
          .thenAnswer((Invocation invocation) async {
        socketOnDataFn('data:$asBobAnswers\n$alice@'.codeUnits);
      });

      await lookupVerbHandler.process('lookup:phone.wavi$bob', connection);

      verify(() => mockOutboundConnection.write('lookup:all:phone.wavi$bob\n'))
          .called(1);
      expect(connection.lastWrittenData, startsWith('data:+44 5678'));
      expect(connection.closed, isFalse);
    });

    test('when it sends lookup:public:phone.wavi@alice, then it gets the value',
        () async {
      await keyValueStore.put(
          'public:phone.wavi$alice', AtData()..data = '+44 1234');

      await lookupVerbHandler.process(
          'lookup:public:phone.wavi$alice', connection);

      expect(connection.lastWrittenData, startsWith('data:+44 1234'));
      expect(connection.closed, isFalse);
    });

    test('when it sends lookup:public:phone.wavi@ALICE, then it gets the value',
        () async {
      await keyValueStore.put(
          'public:phone.wavi$alice', AtData()..data = '+44 1234');

      await lookupVerbHandler.process(
          'lookup:public:phone.wavi@ALICE', connection);

      expect(connection.lastWrittenData, startsWith('data:+44 1234'));
    });
  });

  /// Catalogue: features/lookup/unauthenticated_lookup_owner.feature
  group('Given a connection that has not authenticated', () {
    late LookupVerbHandler lookupVerbHandler;

    setUpAll(() async {
      await verbTestsSetUpAll();
    });

    setUp(() async {
      await verbTestsSetUp();
      lookupVerbHandler = LookupVerbHandler(
          keyValueStore, mockOutboundClientManager, cacheManager, enMgr,
          accessLog: atAccessLog);
    });

    tearDown(() async => await verbTestsTearDown());

    final Map<String, void Function(_ClosableConnection)> connections = {
      'a client has sent from:@alice': (c) => c.metadata.self = true,
      'a peer has sent to:@alice': (c) => c.metadata.toAtSign = alice,
      'a client has sent nothing yet': (c) {},
    };

    for (final MapEntry<String, void Function(_ClosableConnection)> given
        in connections.entries) {
      for (final String lookup in [
        'lookup:public:phone.wavi$bob',
        'lookup:phone.wavi$bob',
      ]) {
        test(
            'and ${given.key}, when it sends $lookup, then it is refused with '
            'AT0009 and closed', () async {
          // NOTE held where a read of phone.wavi@bob would find it; the
          // keystore holds no record a read of public:phone.wavi@bob could
          // find.
          await keyValueStore.put(
              'public:phone.wavi$bob', AtData()..data = 'held');
          final connection = _ClosableConnection();
          given.value(connection);

          await lookupVerbHandler.process(lookup, connection);

          expect(
              connection.lastWrittenData,
              startsWith('error:AT0009:Lookup on a connection that has not '
                  "authenticated may read only @alice's keys, not @bob's"));
          expect(connection.closed, isTrue);
        });
      }
    }

    test('when it sends lookup:phone.wavi@alice, then it gets the public value',
        () async {
      await keyValueStore.put(
          'public:phone.wavi$alice', AtData()..data = '+44 1234');
      final connection = _ClosableConnection()..metadata.self = true;

      await lookupVerbHandler.process('lookup:phone.wavi$alice', connection);

      expect(connection.lastWrittenData, startsWith('data:+44 1234'));
      expect(connection.closed, isFalse);
    });
  });
}

class _ClosableConnection extends DummyInboundConnection {
  bool closed = false;

  @override
  Future<void> close() async {
    closed = true;
  }
}
