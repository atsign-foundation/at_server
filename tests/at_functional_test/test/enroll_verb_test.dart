import 'dart:convert';
import 'dart:io';

import 'package:at_chops/at_chops.dart';
import 'package:at_commons/at_commons.dart';
import 'package:at_demo_data/at_demo_data.dart' as at_demos;
import 'package:at_functional_test/conf/config_util.dart';
import 'package:at_functional_test/connection/outbound_connection_wrapper.dart';
import 'package:at_functional_test/utils/apkam_keys.dart';
import 'package:at_functional_test/utils/auth_utils.dart';
import 'package:at_functional_test/utils/encryption_util.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

void main() {
  OutboundConnectionFactory firstAtSignConnection = OutboundConnectionFactory();
  String firstAtSign =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignName'];
  String firstAtSignHost =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignUrl'];
  int firstAtSignPort =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignPort'];

  String secondAtSign =
      ConfigUtil.getYaml()!['secondAtSignServer']['secondAtSignName'];

  Map<String, String> apkamEncryptedKeysMap = <String, String>{
    'encryptedDefaultEncPrivateKey': EncryptionUtil.encryptValue(
        at_demos.encryptionPrivateKeyMap[firstAtSign]!,
        at_demos.apkamSymmetricKeyMap[firstAtSign]!),
    'encryptedSelfEncKey': EncryptionUtil.encryptValue(
        at_demos.aesKeyMap[firstAtSign]!,
        at_demos.apkamSymmetricKeyMap[firstAtSign]!),
    'encryptedAPKAMSymmetricKey': EncryptionUtil.encryptKey(
        at_demos.apkamSymmetricKeyMap[firstAtSign]!,
        at_demos.encryptionPublicKeyMap[firstAtSign]!)
  };

  setUp(() async {
    await firstAtSignConnection.initiateConnectionWithListener(
        firstAtSign, firstAtSignHost, firstAtSignPort);
  });

  tearDown(() async {
    await firstAtSignConnection.close();
  });

  group('A group of tests to verify apkam enroll requests', () {
    test(
        'A test to verify enroll request on CRAM authenticated connection is auto approved',
        () async {
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String deviceName = "pixel-${Uuid().v4().hashCode}";
      // send an enroll request with the keys from the setEncryptionKeys method
      String enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"$deviceName","namespaces":{"wavi":"rw"},"encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}"}\n';
      String enrollResponse =
          (await firstAtSignConnection.sendRequestToServer(enrollRequest))
              .replaceAll('data:', '');
      var enrollJsonMap = jsonDecode(enrollResponse);
      expect(enrollJsonMap['enrollmentId'], isNotEmpty);
      expect(enrollJsonMap['status'], 'approved');
      // Fetch the enrollment request details
      String enrollFetch =
          'enroll:fetch:{"enrollmentId":"${enrollJsonMap['enrollmentId']}"}';
      String enrollFetchResponse =
          (await firstAtSignConnection.sendRequestToServer(enrollFetch))
              .replaceAll('data:', '');
      Map<dynamic, dynamic> enrollMap = jsonDecode(enrollFetchResponse);
      print(enrollMap);
      expect(enrollMap['appName'], 'wavi');
      expect(enrollMap['deviceName'], deviceName);
      expect(
          enrollMap['namespace'], {'wavi': 'rw', '__manage': 'rw', '*': 'rw'});
    });

    test('enroll:fetch returns the metadata an enroll:request carried',
        () async {
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String deviceName = "pixel-${Uuid().v4().hashCode}";
      // The server stores this map verbatim and has no opinion on its
      // contents; keyPackage is what at_client seals secrets to.
      String metadata =
          '{"keyPackage":{"alg":"xwing","pub":"AAAA"},"note":"opaque"}';
      String enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"$deviceName","namespaces":{"wavi":"rw"},"metadata":$metadata,"encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}"}\n';
      var enrollJsonMap = jsonDecode(
          (await firstAtSignConnection.sendRequestToServer(enrollRequest))
              .replaceAll('data:', ''));
      expect(enrollJsonMap['status'], 'approved');

      Map<dynamic, dynamic> enrollMap = jsonDecode(
          (await firstAtSignConnection.sendRequestToServer(
                  'enroll:fetch:{"enrollmentId":"${enrollJsonMap['enrollmentId']}"}'))
              .replaceAll('data:', ''));
      expect(enrollMap['metadata'],
          {'keyPackage': {'alg': 'xwing', 'pub': 'AAAA'}, 'note': 'opaque'},
          reason: 'the map comes back off the wire whole, so a client can '
              'fetch ONE enrollment instead of listing every one');
    });

    test(
        'A test to verify denying of enroll request on an unauthenticated connection throws error',
        () async {
      var denyEnrollCommand =
          'enroll:deny:{"enrollmentId":"fa8e3cbf-b7d0-4674-a66d-d889914e2d02"}';
      String denyEnrollResponse =
          (await firstAtSignConnection.sendRequestToServer(denyEnrollCommand))
              .replaceAll('error:', '');
      expect(
          denyEnrollResponse
              .contains('Command cannot be executed without auth'),
          true);
    });

    test(
        'A test to verify approving an enroll request on an unauthenticated connection throws error',
        () async {
      String approveEnrollCommand =
          'enroll:approve:{"enrollmentId":"fa8e3cbf-b7d0-4674-a66d-d889914e2d02"}';
      String approveEnrollResponse = (await firstAtSignConnection
              .sendRequestToServer(approveEnrollCommand))
          .replaceAll('error:', '');
      expect(
          approveEnrollResponse
              .contains('Command cannot be executed without auth'),
          true);
    });

    test(
        'A test to verify approving of an invalid enrollmentId on an authenticated connection throws error',
        () async {
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      var dummyEnrollmentId = 'feay891281821899090eye';
      var approveEnrollCommand =
          'enroll:approve:{"enrollmentId":"$dummyEnrollmentId","encryptedDefaultEncryptionPrivateKey": "dummy_encrypted_default_encryption_private_key","encryptedDefaultSelfEncryptionKey":"dummy_encrypted_default_self_encryption_key"}';
      var approveEnrollResponse = (await firstAtSignConnection
              .sendRequestToServer(approveEnrollCommand))
          .replaceAll('error:', '');
      expect(approveEnrollResponse,
          'AT0028:enrollment_id: $dummyEnrollmentId is expired or invalid');
    });

    test(
        'A test to verify denial of an invalid enrollmentId on an authenticated connection should throw an error',
        () async {
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String dummyEnrollmentId = 'feay891281821899090eye';
      String denyEnrollCommand =
          'enroll:deny:{"enrollmentId":"$dummyEnrollmentId"}';
      String denyEnrollResponse =
          (await firstAtSignConnection.sendRequestToServer(denyEnrollCommand))
              .replaceFirst('error:', '');
      expect(denyEnrollResponse,
          'AT0028:enrollment_id: $dummyEnrollmentId is expired or invalid');
    });

    test('enroll request on unauthenticated connection without otp', () async {
      await firstAtSignConnection.sendFrom();
      var enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"apkamPublicKey":"${mintApkamKeys().publicKey}"}\n';
      String enrollResponse =
          (await firstAtSignConnection.sendRequestToServer(enrollRequest))
              .replaceFirst('error:', '');
      expect(
          enrollResponse.contains('invalid otp. Cannot process enroll request'),
          true);
    });

    test(
        'Submit an enroll request on unauthenticated connection with invalid otp',
        () async {
      await firstAtSignConnection.sendFrom();
      var enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"otp":"1234","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey": "dummy_encrypted_symm_key"}\n';
      String enrollResponse =
          (await firstAtSignConnection.sendRequestToServer(enrollRequest))
              .replaceFirst('data:', '');
      expect(
          enrollResponse.contains('invalid otp. Cannot process enroll request'),
          true);
    });

    // Purpose of the tests
    // 1. Do a pkam authentication
    // 2. Send an enroll request
    // 3 . Get an otp from the first client
    // 4. Send an enroll request with otp from the second client
    // 5. First client doesn't approve the enroll request
    // 6. Second client should get an exception as the enroll request is not approved
    test('second enroll request using otp and client denied enrollment request',
        () async {
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      // send an enroll request with the keys from the setEncryptionKeys method
      var enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}"}';
      String enrollResponse =
          await firstAtSignConnection.sendRequestToServer(enrollRequest);
      enrollResponse = enrollResponse.replaceFirst('data:', '');
      var enrollJsonMap = jsonDecode(enrollResponse);
      expect(enrollJsonMap['enrollmentId'], isNotEmpty);
      expect(enrollJsonMap['status'], 'approved');

      String otpResponse =
          (await firstAtSignConnection.sendRequestToServer('otp:get'))
              .replaceAll('data:', '')
              .trim();
      // connect to the second client
      OutboundConnectionFactory socketConnection2 =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await socketConnection2.sendFrom();
      //send second enroll request with otp
      ApkamKeys secondKeys = mintApkamKeys();
      var secondEnrollRequest =
          'enroll:request:{"appName":"buzz","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"otp":"$otpResponse","apkamPublicKey":"${secondKeys.publicKey}","encryptedAPKAMSymmetricKey": "${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}\n';

      var secondEnrollResponse =
          (await socketConnection2.sendRequestToServer(secondEnrollRequest))
              .replaceFirst('data:', '');
      var enrollJson = jsonDecode(secondEnrollResponse);
      expect(enrollJson['enrollmentId'], isNotEmpty);
      expect(enrollJson['status'], 'pending');

      var secondEnrollId = enrollJson['enrollmentId'];
      // deny the enroll request from the first client
      var denyEnrollCommand = 'enroll:deny:{"enrollmentId":"$secondEnrollId"}';
      String denyEnrollResponse =
          (await firstAtSignConnection.sendRequestToServer(denyEnrollCommand))
              .replaceFirst('data:', '');
      var approveJson = jsonDecode(denyEnrollResponse);
      expect(approveJson['status'], 'denied');
      expect(approveJson['enrollmentId'], secondEnrollId);
      // now do the apkam using the enrollment id
      String apkamAuthResponse = await socketConnection2.authenticateConnection(
          authType: AuthType.apkam,
          enrollmentId: secondEnrollId,
          privateKey: secondKeys.privateKey);
      expect(apkamAuthResponse,
          'error:AT0025:enrollment_id: $secondEnrollId is denied');
    });

    // enroll request with only first client
    // Purpose of the test
    // 1. Do a cram authentication
    // 2. Encrypt the default encryption private key and self encryption key with the apkam symmetric key
    // 3. Send an enroll request with above encrypted keys
    // 4. Assert that the enroll request is successful
    // 5. Disconnect the first client
    // 6. Connect to the second client
    // 7. Send an apkam request with the enrollment id from step 4
    // 8. Assert that the apkam request is successful
    // 9. Assert that the scan verb does NOT return the key with __manage namespace
    // 10. Assert that the enroll:list verb returns the enrollment key
    // 11. Assert that the llookup verb on the enrollment key fails
    test('enroll request on CRAM authenticated connection and encryption keys',
        () async {
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      // send an enroll request with the keys from the setEncryptionKeys method
      ApkamKeys keys = mintApkamKeys();
      String enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${keys.publicKey}"}';
      String enrollResponse =
          (await firstAtSignConnection.sendRequestToServer(enrollRequest))
              .replaceFirst('data:', '');
      var enrollJsonMap = jsonDecode(enrollResponse);
      var enrollmentId = enrollJsonMap['enrollmentId'];
      expect(enrollmentId, isNotEmpty);
      expect(enrollJsonMap['status'], 'approved');
      // destroy the first connection
      firstAtSignConnection.close();

      // connect to the second client with the above enrollment ID
      OutboundConnectionFactory socketConnection2 =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await socketConnection2.authenticateConnection(
          authType: AuthType.apkam,
          enrollmentId: enrollmentId,
          privateKey: keys.privateKey);

      // check if scan verb returns apkam namespace
      String scanResponse = await socketConnection2.sendRequestToServer('scan');
      // assert that scan doesn't return key with __manage namespace
      // (even for a '*:rw' + __manage enrollment; enroll:list below is the
      // management path for enrollment keys)
      expect(scanResponse.contains('__manage'), false);

      // enroll:list
      String enrollListResponse =
          await socketConnection2.sendRequestToServer('enroll:list');
      // enrollment key to be checked
      var enrollmentKey = '$enrollmentId.new.enrollments.__manage$firstAtSign';
      expect(enrollListResponse.contains(enrollmentKey), true);

      // llookup of the enrollment key should fail
      String llookupResponse = (await socketConnection2
              .sendRequestToServer('llookup:$enrollmentKey'))
          .replaceFirst('error:', '');
      Map llookupResponseMap = jsonDecode(llookupResponse);
      expect(llookupResponseMap['errorCode'], 'AT0009');
      expect(llookupResponseMap['errorDescription'],
          'UnAuthorized client in request : Connection with enrollment ID $enrollmentId is not authorized to llookup key: $enrollmentKey');
    });

    test('a new app admitted from a legacy connection appears in enroll:list',
        () async {
      // Admitting a second app from the owner's connection, and seeing it in
      // the roster. The legacy connection MINTS the OTP and the new app sends
      // its own request over its own unauthenticated connection, which is the
      // path that exists for admitting a different app: an authenticated
      // connection's own enroll:request enrols ITSELF.
      int randomNumber = Uuid().v4().hashCode;
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.pkam);

      String otp = (await firstAtSignConnection.sendRequestToServer('otp:get'))
          .replaceAll('data:', '')
          .trim();
      OutboundConnectionFactory newApp =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await newApp.sendFrom();
      String enrollRequest =
          'enroll:request:{"appName":"atmosphere-$randomNumber","deviceName":"pixel-$randomNumber","namespaces":{"wavi":"rw"},"otp":"$otp","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"dummy_apkam_$randomNumber"}';
      String enrollResponse =
          (await newApp.sendRequestToServer(enrollRequest))
              .replaceFirst('data:', '');
      var enrollJsonMap = jsonDecode(enrollResponse);
      var enrollmentId = enrollJsonMap['enrollmentId'];
      expect(enrollmentId, isNotEmpty);
      expect(enrollJsonMap['status'], 'pending');
      // enroll:list, read back on the owner's connection
      String enrollListResponse =
          await firstAtSignConnection.sendRequestToServer('enroll:list');
      enrollListResponse = enrollListResponse.replaceAll('data:', '');
      var enrollListResponseMap = jsonDecode(enrollListResponse);
      expect(
          enrollListResponseMap[
              '$enrollmentId.new.enrollments.__manage$firstAtSign']['appName'],
          'atmosphere-$randomNumber');
      expect(
          enrollListResponseMap[
                  '$enrollmentId.new.enrollments.__manage$firstAtSign']
              ['deviceName'],
          'pixel-$randomNumber');
      expect(
          enrollListResponseMap[
                  '$enrollmentId.new.enrollments.__manage$firstAtSign']
              ['namespace']['wavi'],
          'rw');
      expect(
          enrollListResponseMap[
                  '$enrollmentId.new.enrollments.__manage$firstAtSign']
              ['encryptedAPKAMSymmetricKey'],
          'dummy_apkam_$randomNumber');
    });

    // Purpose of the tests
    // 1. Do a pkam authentication
    // 2. Send an enroll request
    //  3 . Get an otp from the first client
    //  4. Send an enroll request with otp from the second client
    //  5. First client approves the enroll request
    test(
        'second enroll request using otp and client approves enrollment request',
        () async {
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      var enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}"}';
      String enrollResponse =
          (await firstAtSignConnection.sendRequestToServer(enrollRequest))
              .replaceFirst('data:', '');
      var enrollJsonMap = jsonDecode(enrollResponse);
      expect(enrollJsonMap['enrollmentId'], isNotEmpty);
      expect(enrollJsonMap['status'], 'approved');

      String otpResponse =
          (await firstAtSignConnection.sendRequestToServer('otp:get'))
              .replaceFirst('data:', '')
              .trim();
      // connect to the second client
      OutboundConnectionFactory socketConnection2 =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await socketConnection2.sendFrom();
      //send second enroll request with otp
      ApkamKeys secondKeys = mintApkamKeys();
      String secondEnrollRequest =
          'enroll:request:{"appName":"buzz","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"otp":"$otpResponse","apkamPublicKey":"${secondKeys.publicKey}","encryptedAPKAMSymmetricKey": "${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}';
      String secondEnrollResponse =
          (await socketConnection2.sendRequestToServer(secondEnrollRequest))
              .replaceFirst('data:', '');
      var enrollJson = jsonDecode(secondEnrollResponse);
      expect(enrollJson['enrollmentId'], isNotEmpty);
      expect(enrollJson['status'], 'pending');
      var secondEnrollId = enrollJson['enrollmentId'];

      // connect to the first client to approve the enroll request
      final encryptionPrivateKeyIV =
          base64Encode(AtChopsUtil.generateRandomIV(16).ivBytes);
      final selfEncryptionKeyIV =
          base64Encode(AtChopsUtil.generateRandomIV(16).ivBytes);
      String approveResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$secondEnrollId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encPrivateKeyIV":"$encryptionPrivateKeyIV","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap['encryptedSelfEncKey']}","selfEncKeyIV":"$selfEncryptionKeyIV"}'))
          .replaceFirst('data:', '');
      var approveJson = jsonDecode(approveResponse);
      expect(approveJson['status'], 'approved');
      expect(approveJson['enrollmentId'], secondEnrollId);

      // close the first connection
      await firstAtSignConnection.close();
      // connect to the second client to do an apkam
      await socketConnection2.authenticateConnection(
          authType: AuthType.apkam,
          enrollmentId: secondEnrollId,
          privateKey: secondKeys.privateKey);

      // keys: answers the enrollment's own two keys by name, and lists none
      for (final String listing in [
        'keys:get:self',
        'keys:get:private',
        'keys:get:public'
      ]) {
        expect(await socketConnection2.sendRequestToServer(listing),
            contains('AT0003'),
            reason: listing);
      }

      var selfKey = '$secondEnrollId.default_self_enc_key.__manage$firstAtSign';
      String selfKeyGetResponse = await socketConnection2
          .sendRequestToServer('keys:get:keyName:$selfKey');
      selfKeyGetResponse = selfKeyGetResponse.replaceFirst('data:', '');
      var selfKeyResponseJson = jsonDecode(selfKeyGetResponse);
      expect(selfKeyResponseJson['value'],
          apkamEncryptedKeysMap['encryptedSelfEncKey']);
      expect(selfKeyResponseJson['iv'], selfEncryptionKeyIV);

      var privateKey =
          '$secondEnrollId.default_enc_private_key.__manage$firstAtSign';
      String privateKeyGetResponse = await socketConnection2
          .sendRequestToServer('keys:get:keyName:$privateKey');
      privateKeyGetResponse = privateKeyGetResponse.replaceFirst('data:', '');
      var privateKeyResponseJson = jsonDecode(privateKeyGetResponse);
      expect(privateKeyResponseJson['value'],
          apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']);
      expect(privateKeyResponseJson['iv'], encryptionPrivateKeyIV);
    });

    test(
        'A test to verify pending enrollment is stored and written on to a monitor connection',
        () async {
      String deviceName = 'pixel-${Uuid().v4().hashCode}';
      var timeStamp = DateTime.now().toUtc().millisecondsSinceEpoch;
      // Fetch notification from this timestamp
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      // Get a TOTP
      var otpResponse =
          await firstAtSignConnection.sendRequestToServer('otp:get');
      otpResponse = otpResponse.replaceFirst('data:', '');
      otpResponse = otpResponse.trim();
      await firstAtSignConnection.close();
      // Connect to unauthenticated socket to send an enrollment request
      firstAtSignConnection = await OutboundConnectionFactory()
          .initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await firstAtSignConnection.sendFrom();
      var secondEnrollRequest =
          'enroll:request:{"appName":"buzz","deviceName": "$deviceName","namespaces":{"buzz":"rw"},"otp":"$otpResponse","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}';
      var secondEnrollResponse =
          await firstAtSignConnection.sendRequestToServer(secondEnrollRequest);
      secondEnrollResponse = secondEnrollResponse.replaceFirst('data:', '');
      var enrollJson = jsonDecode(secondEnrollResponse);
      expect(enrollJson['enrollmentId'], isNotEmpty);
      expect(enrollJson['status'], 'pending');

      SecureSocket monitorSocket =
          await SecureSocket.connect(firstAtSignHost, firstAtSignPort);
      monitorSocket.listen(expectAsync1((data) {
        String serverResponse = utf8.decode(data);
        serverResponse = serverResponse.trim();
        // From response starts with "data:_"
        if (serverResponse.startsWith('data:_')) {
          serverResponse = serverResponse.replaceAll('data:', '');
          serverResponse =
              serverResponse.substring(0, serverResponse.indexOf('\n'));
          var cramSecret = AuthenticationUtils.getCRAMDigest(
              firstAtSign, serverResponse.trim());
          monitorSocket.write('cram:$cramSecret\n');
        }
        // CRAM Response starts-with "data:success"
        else if (serverResponse.startsWith('data:success')) {
          monitorSocket.write('monitor:selfNotifications:$timeStamp\n');
        }
        // Response on monitor starts with "notification:"
        else if (serverResponse.startsWith('notification:')) {
          expect(
              serverResponse.contains(
                  '${enrollJson['enrollmentId']}.new.enrollments.__manage'),
              true);
          Map notificationValue = jsonDecode(jsonDecode(
              serverResponse.replaceAll('notification: ', ''))['value']);
          expect(notificationValue['appName'], 'buzz');
          expect(notificationValue['deviceName'], deviceName);
          expect(notificationValue['namespace'], {'buzz': 'rw'});
          // TODO remove encryptedApkamSymmetricKey and use encryptedAPKAMSymmetricKey constant name in future
          expect(notificationValue['encryptedApkamSymmetricKey'],
              apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']);
          expect(notificationValue['encryptedAPKAMSymmetricKey'],
              apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']);
          monitorSocket.close();
        }
        /* Setting count to 4 to wait until server returns 4 responses
      1. On creating a connection, server returns "@"
      2. On sending from request, server returns from challenge
      3. On sending a cram request, server returns "data:success"
      4. On sending monitor request, server returns enrollment request
        */
      }, count: 4));
      monitorSocket.write('from:${firstAtSign.toString().trim()}\n');
    });

    test('A test to verify enrolled client can do legacy pkam auth', () async {
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      // send an enroll request with the keys from the setEncryptionKeys method
      String enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}"}';
      String enrollResponse =
          (await firstAtSignConnection.sendRequestToServer(enrollRequest))
              .replaceFirst('data:', '');
      var enrollJsonMap = jsonDecode(enrollResponse);
      String enrollmentId = enrollJsonMap['enrollmentId'];
      expect(enrollmentId, isNotEmpty);
      expect(enrollJsonMap['status'], 'approved');
      await firstAtSignConnection.close();
      // PKAM Auth
      await firstAtSignConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.pkam);
    });

    test(
        'A test to verify exception is thrown when an enrollment request with existing appName and deviceName is submitted',
        () async {
      String deviceName = 'pixel-${Uuid().v4().hashCode}';
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      // send an enroll request with the keys from the setEncryptionKeys method
      var enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"$deviceName","namespaces":{"wavi":"rw"},"encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}"}';
      String enrollResponse =
          await firstAtSignConnection.sendRequestToServer(enrollRequest);
      enrollResponse = enrollResponse.replaceFirst('data:', '');
      var enrollJsonMap = jsonDecode(enrollResponse);
      expect(enrollJsonMap['enrollmentId'], isNotEmpty);
      expect(enrollJsonMap['status'], 'approved');

      await firstAtSignConnection.sendRequestToServer('otp:put:ABC123');

      // connect to the second client
      OutboundConnectionFactory socketConnection2 =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await socketConnection2.sendFrom();
      //send second enroll request with otp
      var secondEnrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"$deviceName","namespaces":{"buzz":"rw"},"otp":"ABC123","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey": "${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}\n';
      var secondEnrollResponse =
          (await socketConnection2.sendRequestToServer(secondEnrollRequest))
              .replaceAll('error:', '');
      expect(secondEnrollResponse,
          'AT0032-Exception: Another enrollment with id ${enrollJsonMap['enrollmentId']} exists with the app name: wavi and device name: $deviceName in approved state');
    });
  });

  group('The published _apsk is the client\'s own, in the shape it sent', () {
    // Observable surface, so exercised over the wire rather than only in the
    // handler's unit tests. Two things are observable and neither is visible
    // to a unit test: the BYTES a verifier resolves at
    // `public:_apsk.<id>.a.__e@<atSign>`, and what an operator sees on the
    // enrollment record through `enroll:list`.
    //
    // This is also the enroll:approve branch specifically — the self-enrollment
    // tests cover the auto-approve one, which publishes from a different call
    // site with a different value in hand.

    /// CRAM-authenticates [firstAtSignConnection] and gives it an approved
    /// enrollment, which is what carries `__manage` and therefore the
    /// authority to approve the enrollments under test.
    ///
    /// Called once per test, not from [enrolThroughApproval]: CRAM is a
    /// once-per-connection step, and a test that enrols twice must not try to
    /// re-run it.
    Future<void> becomeApprover() async {
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      expect(
          jsonDecode((await firstAtSignConnection.sendRequestToServer(
                  'enroll:request:{"appName":"apsk-approver","deviceName":"device-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"apkamPublicKey":"${mintApkamKeys().publicKey}"}\n'))
              .replaceAll('data:', ''))['status'],
          'approved');
    }

    /// Runs the standard OTP -> pending -> approve flow with [apskField]
    /// spliced into the `enroll:request` JSON, and returns the enrollment id.
    /// [becomeApprover] must have run on this connection first.
    Future<String> enrolThroughApproval(String apskField) async {
      final otp = (await firstAtSignConnection.sendRequestToServer('otp:get'))
          .replaceFirst('data:', '')
          .trim();

      // On its own connection: the enrollment rate limiter is per-connection.
      final enrolee = await OutboundConnectionFactory()
          .initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await enrolee.sendFrom();
      final requested = jsonDecode((await enrolee.sendRequestToServer(
              'enroll:request:{"appName":"apsk-app","deviceName":"device-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"otp":"$otp","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"$apskField}\n'))
          .replaceAll('data:', ''));
      expect(requested['status'], 'pending');
      final enrollmentId = requested['enrollmentId'];
      await enrolee.close();

      // Nothing is published while the enrollment is only pending — the
      // approval is what puts the key in place.
      expect(
          await firstAtSignConnection.sendRequestToServer(
              'llookup:public:_apsk.$enrollmentId.a.__e$firstAtSign'),
          contains('key not found'));

      expect(
          jsonDecode((await firstAtSignConnection.sendRequestToServer(
                  'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}"}'))
              .replaceAll('data:', ''))['status'],
          'approved');

      return enrollmentId;
    }

    /// What a verifier resolves — the raw stored value, `data:` stripped and
    /// nothing decoded.
    Future<String> resolveApsk(String enrollmentId) async =>
        (await firstAtSignConnection.sendRequestToServer(
                'llookup:public:_apsk.$enrollmentId.a.__e$firstAtSign'))
            .trim()
            .replaceFirst('data:', '');

    test('the array form is published on approval, JSON-encoded and intact',
        () async {
      // Carries a field the atServer has no code for, on purpose: the value is
      // opaque, so what a verifier resolves must be what the enrollee composed
      // and nothing the server could have derived from the record.
      final composed = {
        'v': 1,
        'keys': [
          {'kid': 'k', 'use': 'sign', 'alg': 'mldsa65', 'pub': 'bWxkc2E='}
        ],
        'extraFieldTheServerMustNotDrop': ['a', 'b'],
      };

      await becomeApprover();
      final enrollmentId =
          await enrolThroughApproval(',"apsk":${jsonEncode(composed)}');
      expect(jsonDecode(await resolveApsk(enrollmentId)), composed);
    });

    test('the bare form is published on approval VERBATIM, not JSON-encoded',
        () async {
      // The property that matters is about the bytes, not the record: every
      // deployed _apsk consumer base64-decodes what it fetches as an RSA key,
      // and a quoted string is not what that parser reads. A
      // jsonDecode-based assertion would pass on both spellings, so this one
      // compares raw and rejects the encoded form explicitly.
      const bare =
          'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAapprovepathkey';

      await becomeApprover();
      final enrollmentId =
          await enrolThroughApproval(',"apskLegacy":${jsonEncode(bare)}');
      final resolved = await resolveApsk(enrollmentId);
      expect(resolved, bare);
      expect(resolved, isNot(jsonEncode(bare)));
    });

    test('enroll:list shows which shape an enrollment carries, and only that '
        'one', () async {
      // enroll:list returns the whole enrollment record, so the shape is
      // operator-visible. The "only that one" half is what stops a record
      // holding both, where the published value would depend on a precedence
      // rule nobody stated.
      final array = {
        'v': 1,
        'keys': [
          {'kid': 'k', 'use': 'sign', 'alg': 'mldsa65', 'pub': 'YXJyYXk='}
        ]
      };
      const bare = 'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAlistedkey';

      await becomeApprover();
      final arrayId = await enrolThroughApproval(',"apsk":${jsonEncode(array)}');
      final bareId =
          await enrolThroughApproval(',"apskLegacy":${jsonEncode(bare)}');

      final listed = jsonDecode(
          (await firstAtSignConnection.sendRequestToServer('enroll:list'))
              .replaceFirst('data:', '')) as Map;

      Map recordFor(String id) => listed.entries
          .firstWhere((e) => (e.key as String).startsWith('$id.'))
          .value as Map;

      final arrayRecord = recordFor(arrayId);
      expect(arrayRecord['apsk'], array);
      expect(arrayRecord.containsKey('apskLegacy'), false);

      final bareRecord = recordFor(bareId);
      expect(bareRecord['apskLegacy'], bare);
      expect(bareRecord.containsKey('apsk'), false);
    });
  });

  group('A group of tests related to APKAM revoke operation', () {
    test(
        'A test to verify enrollment revoke operation on own connection results in error',
        () async {
      // Send an enrollment request on the authenticated connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      ApkamKeys keys = mintApkamKeys();
      String enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"apkamPublicKey":"${keys.publicKey}"}';
      String enrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(enrollRequest);
      String enrollmentId = jsonDecode(
          enrollmentResponse.replaceAll('data:', ''))['enrollmentId'];

      //Create a new connection to login using the APKAM
      OutboundConnectionFactory socketConnection2 =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      String authResponse = await socketConnection2.authenticateConnection(
          authType: AuthType.apkam,
          enrollmentId: enrollmentId,
          privateKey: keys.privateKey);
      expect(authResponse.trim(), 'data:success');
      await socketConnection2.close();

      // Revoke the enrollment
      String revokeEnrollmentCommand =
          'enroll:revoke:{"enrollmentId":"$enrollmentId"}';
      String revokeEnrollmentResponse = await firstAtSignConnection
          .sendRequestToServer(revokeEnrollmentCommand);
      var revokeEnrollmentMap =
          jsonDecode(revokeEnrollmentResponse.replaceAll('error:', ''));
      expect(revokeEnrollmentMap['errorCode'], 'AT0031');
      expect(revokeEnrollmentMap['errorDescription'],
          'Cannot revoke self enrollment : Current client cannot revoke its own enrollment');
    });

    test('A test to verify enrollment revoke on own enrollment with force flag',
        () async {
      // Send an enrollment request on the authenticated connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      ApkamKeys keys = mintApkamKeys();
      String enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"apkamPublicKey":"${keys.publicKey}"}';
      String enrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(enrollRequest);
      String enrollmentId = jsonDecode(
          enrollmentResponse.replaceAll('data:', ''))['enrollmentId'];

      //Create a new connection to login using the APKAM
      OutboundConnectionFactory socketConnection2 =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      String authResponse = await socketConnection2.authenticateConnection(
          authType: AuthType.apkam,
          enrollmentId: enrollmentId,
          privateKey: keys.privateKey);
      expect(authResponse.trim(), 'data:success');
      await socketConnection2.close();

      // Revoke the enrollment
      String revokeEnrollmentCommand =
          'enroll:revoke:force:{"enrollmentId":"$enrollmentId"}';
      String revokeEnrollmentResponse = await firstAtSignConnection
          .sendRequestToServer(revokeEnrollmentCommand);
      var revokeEnrollmentMap =
          jsonDecode(revokeEnrollmentResponse.replaceAll('data:', ''));
      expect(revokeEnrollmentMap['status'], 'revoked');
      expect(revokeEnrollmentMap['enrollmentId'], enrollmentId);
      expect(revokeEnrollmentMap['message'],
          "Enrollment is revoked. Closing the connection in 10 seconds");

      socketConnection2 = await OutboundConnectionFactory()
          .initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      String pkamResult = await socketConnection2.authenticateConnection(
          authType: AuthType.apkam,
          enrollmentId: enrollmentId,
          privateKey: keys.privateKey);
      await socketConnection2.close();
      assert(pkamResult.contains('enrollment_id: $enrollmentId is revoked'));
    });

    test(
        'A test to verify a revoked enrollment cannot APKAM authenticate on subsequent connections',
        () async {
      // Send an enrollment request on the authenticated connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String enrollRequest =
          'enroll:request:{"appName":"wavi-${Uuid().v4().hashCode}","deviceName":"pixel","namespaces":{"wavi":"rw"},"apkamPublicKey":"${mintApkamKeys().publicKey}"}\n';
      String enrollResponse =
          (await firstAtSignConnection.sendRequestToServer(enrollRequest))
              .replaceAll('data:', '');
      expect(jsonDecode(enrollResponse)['status'], 'approved');

      String otpResponse =
          (await firstAtSignConnection.sendRequestToServer('otp:get'))
              .replaceFirst('data:', '')
              .trim();

      // connect to the second client and send an enroll request with the otp
      OutboundConnectionFactory secondConnection =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await secondConnection.sendFrom();
      ApkamKeys secondKeys = mintApkamKeys();
      String secondEnrollRequest =
          'enroll:request:{"appName":"buzz","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"buzz":"rw"},"otp":"$otpResponse","apkamPublicKey":"${secondKeys.publicKey}","encryptedAPKAMSymmetricKey" : "${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}\n';
      String secondEnrollResponse =
          (await secondConnection.sendRequestToServer(secondEnrollRequest))
              .replaceAll('data:', '');
      var enrollJson = jsonDecode(secondEnrollResponse);
      expect(enrollJson['status'], 'pending');
      String secondEnrollmentId = enrollJson['enrollmentId'];

      // approve the enroll request from the first client
      String approveResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$secondEnrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap["encryptedDefaultEncPrivateKey"]}","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap["encryptedSelfEncKey"]}"}'))
          .replaceAll('data:', '');
      expect(jsonDecode(approveResponse)['status'], 'approved');

      // Assert the enrollment can APKAM authenticate before the revoke, so the
      // refusal below is attributable to the revoke and not to a broken setup.
      await secondConnection.close();
      OutboundConnectionFactory beforeRevokeConnection =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      expect(
          await beforeRevokeConnection.authenticateConnection(
              authType: AuthType.apkam,
              enrollmentId: secondEnrollmentId,
              privateKey: secondKeys.privateKey),
          'data:success');
      await beforeRevokeConnection.close();

      // Revoke the enrollment - no force flag; this is another client's
      // enrollment, not the revoking connection's own.
      String revokeEnrollmentResponse = (await firstAtSignConnection
              .sendRequestToServer(
                  'enroll:revoke:{"enrollmentId":"$secondEnrollmentId"}'))
          .replaceAll('data:', '');
      var revokeEnrollmentMap = jsonDecode(revokeEnrollmentResponse);
      expect(revokeEnrollmentMap['status'], 'revoked');
      expect(revokeEnrollmentMap['enrollmentId'], secondEnrollmentId);

      // Every subsequent APKAM authentication on a fresh connection is refused
      for (int attempt = 1; attempt <= 2; attempt++) {
        OutboundConnectionFactory afterRevokeConnection =
            await OutboundConnectionFactory().initiateConnectionWithListener(
                firstAtSign, firstAtSignHost, firstAtSignPort);
        String apkamAuthResponse =
            await afterRevokeConnection.authenticateConnection(
                authType: AuthType.apkam,
                enrollmentId: secondEnrollmentId,
                privateKey: secondKeys.privateKey);
        await afterRevokeConnection.close();
        expect(apkamAuthResponse.trim(),
            'error:AT0027:enrollment_id: $secondEnrollmentId is revoked',
            reason: 'APKAM attempt $attempt after revoke should be refused');
      }
    });

    test(
        'A test to verify revoke operation cannot be performed on an unauthenticated connection',
        () async {
      // Send an enrollment request on the authenticated connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"apkamPublicKey":"${mintApkamKeys().publicKey}"}';
      var enrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(enrollRequest);
      String enrollmentId = jsonDecode(
          enrollmentResponse.replaceAll('data:', ''))['enrollmentId'];

      OutboundConnectionFactory socketConnection2 =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      String revokeEnrollmentCommand =
          'enroll:revoke:{"enrollmentid":"$enrollmentId"}';
      String revokeEnrollmentResponse =
          await socketConnection2.sendRequestToServer(revokeEnrollmentCommand);
      expect(revokeEnrollmentResponse.trim(),
          'error:AT0401-Exception: Command cannot be executed without auth');
    });
  });

  group('A group of tests related to APKAM unrevoke operation', () {
    test('A test to verify enrollment unrevoke operation', () async {
      // Send an enrollment request on the authenticated connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String enrollRequest =
          'enroll:request:{"appName":"wavi-${Uuid().v4().hashCode}","deviceName":"pixel","namespaces":{"wavi":"rw"},"apkamPublicKey":"${mintApkamKeys().publicKey}"}\n';
      String enrollResponse =
          (await firstAtSignConnection.sendRequestToServer(enrollRequest))
              .replaceAll('data:', '');
      var enrollJsonMap = jsonDecode(enrollResponse);
      expect(enrollJsonMap['enrollmentId'], isNotEmpty);
      expect(enrollJsonMap['status'], 'approved');

      String otpResponse =
          await firstAtSignConnection.sendRequestToServer('otp:get');
      otpResponse = otpResponse.replaceFirst('data:', '');
      otpResponse = otpResponse.trim();

      // connect to the second client
      OutboundConnectionFactory secondConnection =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await secondConnection.sendFrom();

      //send second enroll request with otp
      ApkamKeys secondKeys = mintApkamKeys();
      var secondEnrollRequest =
          'enroll:request:{"appName":"buzz","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"buzz":"rw"},"otp":"$otpResponse","apkamPublicKey":"${secondKeys.publicKey}","encryptedAPKAMSymmetricKey" : "${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}\n';
      var secondEnrollResponse =
          (await secondConnection.sendRequestToServer(secondEnrollRequest))
              .replaceAll('data:', '');
      var enrollJson = jsonDecode(secondEnrollResponse);
      expect(enrollJson['enrollmentId'], isNotEmpty);
      expect(enrollJson['status'], 'pending');
      String secondEnrollmentId = enrollJson['enrollmentId'];

      // connect to the first client to approve the enroll request
      var approveResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$secondEnrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap["encryptedDefaultEncPrivateKey"]}","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap["encryptedSelfEncKey"]}"}'))
          .replaceAll('data:', '');
      var approveJson = jsonDecode(approveResponse);
      expect(approveJson['status'], 'approved');
      expect(approveJson['enrollmentId'], secondEnrollmentId);

      String revokeCommand =
          'enroll:revoke:{"enrollmentId":"$secondEnrollmentId"}';
      String revokeEnrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(revokeCommand);
      var revokeEnrollmentMap =
          jsonDecode(revokeEnrollmentResponse.replaceAll('data:', ''));
      expect(revokeEnrollmentMap['status'], 'revoked');
      expect(revokeEnrollmentMap['enrollmentId'], secondEnrollmentId);
      // unrevoke command
      String unrevokeCommand =
          'enroll:unrevoke:{"enrollmentId":"$secondEnrollmentId"}';
      String unrevokeEnrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(unrevokeCommand);
      var unrevokeEnrollmentMap =
          jsonDecode(unrevokeEnrollmentResponse.replaceAll('data:', ''));
      expect(unrevokeEnrollmentMap['status'], 'approved');
      expect(unrevokeEnrollmentMap['enrollmentId'], secondEnrollmentId);
      firstAtSignConnection.close();

      // Perform APKAM authentication with approved enrollment-id
      OutboundConnectionFactory enrollmentAuthenticatedConnection =
          OutboundConnectionFactory();
      await enrollmentAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      String authResponse =
          await enrollmentAuthenticatedConnection.authenticateConnection(
              authType: AuthType.apkam,
              enrollmentId: secondEnrollmentId,
              privateKey: secondKeys.privateKey);
      expect(authResponse, 'data:success');
    });

    test(
        'A test to verify unrevoke operation cannot be performed without revoke enrollment first',
        () async {
      // Send an enrollment request on the authenticated connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String enrollRequest =
          'enroll:request:{"appName":"wavi-${Uuid().v4().hashCode}","deviceName":"pixel","namespaces":{"wavi":"rw"},"apkamPublicKey":"${mintApkamKeys().publicKey}"}\n';
      String enrollResponse =
          (await firstAtSignConnection.sendRequestToServer(enrollRequest))
              .replaceAll('data:', '');
      var enrollJsonMap = jsonDecode(enrollResponse);
      expect(enrollJsonMap['enrollmentId'], isNotEmpty);
      expect(enrollJsonMap['status'], 'approved');

      String otpResponse =
          await firstAtSignConnection.sendRequestToServer('otp:get');
      otpResponse = otpResponse.replaceFirst('data:', '');
      otpResponse = otpResponse.trim();

      // connect to the second client
      OutboundConnectionFactory secondConnection =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await secondConnection.sendFrom();

      //send second enroll request with otp
      var secondEnrollRequest =
          'enroll:request:{"appName":"buzz","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"buzz":"rw"},"otp":"$otpResponse","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey" : "${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}\n';
      var secondEnrollResponse =
          (await secondConnection.sendRequestToServer(secondEnrollRequest))
              .replaceAll('data:', '');
      var enrollJson = jsonDecode(secondEnrollResponse);
      expect(enrollJson['enrollmentId'], isNotEmpty);
      expect(enrollJson['status'], 'pending');
      String secondEnrollmentId = enrollJson['enrollmentId'];

      // connect to the first client to approve the enroll request
      var approveResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$secondEnrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap["encryptedDefaultEncPrivateKey"]}","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap["encryptedSelfEncKey"]}"}'))
          .replaceAll('data:', '');
      var approveJson = jsonDecode(approveResponse);
      expect(approveJson['status'], 'approved');
      expect(approveJson['enrollmentId'], secondEnrollmentId);
      String unrevokeEnrollmentResponse =
          (await firstAtSignConnection.sendRequestToServer(
                  'enroll:unrevoke:{"enrollmentId":"$secondEnrollmentId"}'))
              .replaceAll('error:', '');
      expect(jsonDecode(unrevokeEnrollmentResponse)['errorDescription'],
          'Illegal state exception : Failed to unrevoke enrollment id: $secondEnrollmentId. Cannot un-revoke a approved enrollment. Only revoked enrollments can be un-revoked');
    });
  });

  group('A group of negative tests on enroll verb', () {
    late String enrollmentId;
    late String enrollmentResponse;

    setUp(() async {
      await firstAtSignConnection.authenticateConnection();
      // Get TOTP from server
      String otp = (await firstAtSignConnection.sendRequestToServer('otp:get'))
          .replaceFirst('data:', '')
          .trim();
      // Close the connection and create a new connection and send an enrollment
      // request on an unauthenticated connection.
      OutboundConnectionFactory unauthenticatedConnection =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await unauthenticatedConnection.sendFrom();
      String enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"otp":"$otp","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey" : "${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}';
      enrollmentResponse =
          await unauthenticatedConnection.sendRequestToServer(enrollRequest);
      enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
      enrollmentId = jsonDecode(enrollmentResponse)['enrollmentId'];
      await unauthenticatedConnection.close();
    });

    test(
        'A test to verify error is returned when pending enrollment is revoked',
        () async {
      // Revoke enrollment on an authenticate connection
      enrollmentResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:revoke:{"enrollmentId":"$enrollmentId"}'))
          .replaceFirst('error:', '');
      expect(jsonDecode(enrollmentResponse)['errorCode'], 'AT0032');
      expect(jsonDecode(enrollmentResponse)['errorDescription'],
          'Illegal state exception : Failed to revoke enrollment id: $enrollmentId. Cannot revoke a pending enrollment. Only approved enrollments can be revoked');
    });

    test(
        'A test to verify error is returned when denied enrollment is approved',
        () async {
      // Deny enrollment on an authenticate connection
      enrollmentResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:deny:{"enrollmentId":"$enrollmentId"}'))
          .replaceFirst('data:', '');

      expect(jsonDecode(enrollmentResponse)['status'], 'denied');
      expect(jsonDecode(enrollmentResponse)['enrollmentId'], enrollmentId);
      // Approve enrollment
      enrollmentResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap['encryptedSelfEncKey']}"}'))
          .replaceAll('error:', '');
      expect(
          jsonDecode(enrollmentResponse)['errorDescription'],
          'Illegal state exception : Failed to approve enrollment id: $enrollmentId. Cannot approve a denied enrollment. '
          'Only pending enrollments can be approved');
    });

    test('A test to verify error is returned when denied enrollment is revoked',
        () async {
      // Deny enrollment on an authenticate connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.pkam);
      enrollmentResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:deny:{"enrollmentId":"$enrollmentId"}'))
          .replaceAll('data:', '');
      expect(jsonDecode(enrollmentResponse)['status'], 'denied');
      expect(jsonDecode(enrollmentResponse)['enrollmentId'], enrollmentId);
      // Revoke enrollment
      enrollmentResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:revoke:{"enrollmentId":"$enrollmentId"}'))
          .replaceAll('error:', '');
      expect(
          jsonDecode(enrollmentResponse)['errorDescription'],
          'Illegal state exception : Failed to revoke enrollment id: $enrollmentId. Cannot revoke a denied enrollment. '
          'Only approved enrollments can be revoked');
    });

    test('A test to verify revoked enrollment cannot be approved', () async {
      // Approve enrollment
      await firstAtSignConnection.authenticateConnection();
      enrollmentResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap['encryptedSelfEncKey']}"}'))
          .replaceAll('data:', '');
      expect(jsonDecode(enrollmentResponse)['status'], 'approved');
      expect(jsonDecode(enrollmentResponse)['enrollmentId'], enrollmentId);
      // Revoke enrollment
      enrollmentResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:revoke:{"enrollmentId":"$enrollmentId"}'))
          .replaceAll('data:', '');
      expect(jsonDecode(enrollmentResponse)['status'], 'revoked');
      expect(jsonDecode(enrollmentResponse)['enrollmentId'], enrollmentId);
      // Approve a revoked enrollment
      enrollmentResponse = (await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap['encryptedSelfEncKey']}"}'))
          .replaceAll('error:', '');
      expect(
          jsonDecode(enrollmentResponse)['errorDescription'],
          'Illegal state exception : Failed to approve enrollment id: $enrollmentId. Cannot approve a revoked enrollment. '
          'Only pending enrollments can be approved');
    });
  });

  /// Catalogue: features/enrollment/requested_key_expiry_bound.feature
  group('A request asking for a key expiry outside the bound is refused', () {
    test('3155760000001', () async {
      await firstAtSignConnection.authenticateConnection();
      final String otp =
          (await firstAtSignConnection.sendRequestToServer('otp:get'))
              .replaceFirst('data:', '')
              .trim();
      final String deviceName = 'pixel-${Uuid().v4().hashCode}';
      final OutboundConnectionFactory newDevice =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await newDevice.sendFrom();
      addTearDown(newDevice.close);

      final String response = await newDevice.sendRequestToServer(
          'enroll:request:{"appName":"wavi","deviceName":"$deviceName","namespaces":{"wavi":"rw"},"otp":"$otp","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}","apkamKeysExpiryInMillis":3155760000001}');

      expect(response, startsWith('error:AT0022'));
      expect(
          response,
          contains('apkamKeysExpiryInMillis must be a whole number of '
              'milliseconds from 0 to 3155760000000'));
      final String listed =
          await firstAtSignConnection.sendRequestToServer('enroll:list');
      expect(listed, startsWith('data:'));
      expect(listed, isNot(contains(deviceName)));
    });
  });

  group('A group of test related to Rate limiting enrollment requests', () {
    /// One OTP. Each is stored under its own key, so several can be
    /// outstanding at once - which is what lets these tests fetch every OTP
    /// they need BEFORE the rate-limit window opens, instead of spending a
    /// round trip inside the window they are measuring.
    Future<String> freshOtp(OutboundConnectionFactory conn) async =>
        (await conn.sendRequestToServer('otp:get'))
            .replaceAll('data:', '')
            .trim();

    /// An enroll request with a unique (appName, deviceName) and the given
    /// OTP. Only the OTP varies between the requests these tests send.
    String enrollRequestFor(String otp) =>
        'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"otp":"$otp","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey" : "${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}';

    setUp(() async {
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String configResponse = await firstAtSignConnection
          .sendRequestToServer('config:set:maxRequestsPerTimeFrame=1');
      expect(configResponse.trim(), 'data:ok');
      // 2000ms, not 100ms. Every test below has to fit its two enroll
      // requests inside this window, and at 100ms the window was smaller than
      // the round trips the tests themselves make - so on a loaded runner the
      // first request aged out before the second arrived and the refusal
      // under test never came. Measured against a dual-mode VE, the in-window
      // work is ~25ms, so this is roughly an 80x margin. The limiter is a
      // sliding window over request timestamps, so widening it changes only
      // the room the test has, not what is being tested.
      configResponse = await firstAtSignConnection
          .sendRequestToServer('config:set:timeFrameInMillis=2000');
      expect(configResponse.trim(), 'data:ok');
    });

    test(
        'A test to verify exception is thrown when request exceed the configured limit',
        () async {
      OutboundConnectionFactory unAuthenticatedConnection =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      // Both OTPs are fetched BEFORE the first request, so no otp:get round
      // trip sits inside the window the test is measuring. Each OTP is stored
      // under its own key, so two can be outstanding at once.
      String otp1 = await freshOtp(firstAtSignConnection);
      String otp2 = await freshOtp(firstAtSignConnection);
      var enrollRequest = enrollRequestFor(otp1);
      String enrollmentResponse =
          await unAuthenticatedConnection.sendRequestToServer(enrollRequest);
      Map enrollmentResponseMap =
          jsonDecode(enrollmentResponse.replaceAll('data:', ''));
      expect(enrollmentResponseMap['status'], 'pending');
      expect(enrollmentResponseMap['enrollmentId'], isNotNull);

      // Immediately, with nothing in between.
      enrollRequest = '${enrollRequestFor(otp2)}\n';
      enrollmentResponse =
          (await unAuthenticatedConnection.sendRequestToServer(enrollRequest))
              .replaceAll('error:', '');
      expect(
          enrollmentResponse.contains(
              'Enrollment requests have exceeded the limit within the specified time frame'),
          true);
    });

    test('A test to verify request is successful after the time window',
        () async {
      OutboundConnectionFactory unAuthenticatedConnection =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();

      // Pre-fetched, so the window contains only the two enroll requests.
      String otp1 = await freshOtp(firstAtSignConnection);
      String otp2 = await freshOtp(firstAtSignConnection);
      String enrollRequest = enrollRequestFor(otp1);
      String enrollmentResponse =
          (await unAuthenticatedConnection.sendRequestToServer(enrollRequest))
              .replaceAll('data:', '');

      Map enrollmentResponseMap = jsonDecode(enrollmentResponse);
      expect(enrollmentResponseMap['status'], 'pending');
      expect(enrollmentResponseMap['enrollmentId'], isNotNull);

      enrollRequest = enrollRequestFor(otp2);
      enrollmentResponse =
          (await unAuthenticatedConnection.sendRequestToServer(enrollRequest))
              .replaceAll('error:', '');
      expect(
          enrollmentResponse.contains(
              'Enrollment requests have exceeded the limit within the specified time frame'),
          true);
      // Past the window, so the first request has aged out of it. Must exceed
      // the 2000ms configured in setUp; the refused request above spent no
      // OTP, because the limit is checked before the OTP is validated, so the
      // same request can simply be retried.
      await Future.delayed(Duration(milliseconds: 2200));
      enrollmentResponse =
          (await unAuthenticatedConnection.sendRequestToServer(enrollRequest))
              .replaceAll('data:', '');
      enrollmentResponseMap = jsonDecode(enrollmentResponse);
      expect(enrollmentResponseMap['status'], 'pending');
      expect(enrollmentResponseMap['enrollmentId'], isNotNull);
    });

    test('A test to verify rate limit is per connection', () async {
      OutboundConnectionFactory unAuthenticatedConnection =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();

      // All three OTPs and the second connection are prepared BEFORE the
      // window opens. The third request has to land INSIDE the window for
      // this test to mean anything: if it arrives after the window has rolled
      // over it is accepted because the limit expired, not because limits are
      // per connection, and the test passes without testing anything.
      String otp1 = await freshOtp(firstAtSignConnection);
      String otp2 = await freshOtp(firstAtSignConnection);
      String otp3 = await freshOtp(firstAtSignConnection);
      OutboundConnectionFactory secondUnAuthenticatedConnection2 =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      await secondUnAuthenticatedConnection2.sendFrom();

      final windowOpened = Stopwatch()..start();
      var enrollRequest = enrollRequestFor(otp1);
      String enrollmentResponse =
          (await unAuthenticatedConnection.sendRequestToServer(enrollRequest))
              .replaceAll('data:', '');

      Map enrollmentResponseMap = jsonDecode(enrollmentResponse);
      expect(enrollmentResponseMap['status'], 'pending');
      expect(enrollmentResponseMap['enrollmentId'], isNotNull);

      enrollRequest = enrollRequestFor(otp2);
      enrollmentResponse =
          (await unAuthenticatedConnection.sendRequestToServer(enrollRequest))
              .replaceAll('error:', '');
      expect(
          enrollmentResponse.contains(
              'Enrollment requests have exceeded the limit within the specified time frame'),
          true);

      enrollRequest = enrollRequestFor(otp3);
      enrollmentResponse = await secondUnAuthenticatedConnection2
          .sendRequestToServer(enrollRequest);
      windowOpened.stop();
      enrollmentResponseMap =
          jsonDecode(enrollmentResponse.replaceAll('data:', ''));
      expect(enrollmentResponseMap['status'], 'pending');
      expect(enrollmentResponseMap['enrollmentId'], isNotNull);
      expect(windowOpened.elapsedMilliseconds, lessThan(2000),
          reason: 'the acceptance above only demonstrates per-connection '
              'limits if it happened while the first connection was still '
              'rate limited. If this run took longer than the window, the '
              'third request was accepted because the window rolled over');
    });

    tearDown(() async {
      await firstAtSignConnection
          .sendRequestToServer('config:reset:maxRequestsAllowed');
      await firstAtSignConnection
          .sendRequestToServer('config:reset:timeWindowInMills');
    });
  });

  group('A group of tests related to fetching latest commit id', () {
    String enrollmentResponse;
    late String enrollmentId;
    late ApkamKeys keys;
    setUp(() async {
      // Get TOTP from server
      await firstAtSignConnection.authenticateConnection();
      String otp = await firstAtSignConnection.sendRequestToServer('otp:get');
      otp = otp.replaceFirst('data:', '');
      await firstAtSignConnection.close();
      // Close the connection and create a new connection and send an enrollment request on an
      // unauthenticated connection.
      await firstAtSignConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await firstAtSignConnection.sendFrom();
      keys = mintApkamKeys();
      String enrollRequest =
          'enroll:request:{"appName":"my-first-app","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw","buzz":"r"},"otp":"$otp","apkamPublicKey":"${keys.publicKey}","encryptedAPKAMSymmetricKey" : "${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}';
      enrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(enrollRequest);
      enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
      enrollmentId = jsonDecode(enrollmentResponse)['enrollmentId'];
      enrollmentId = enrollmentId.trim();
      await firstAtSignConnection.close();
    });

    /// The purpose of the test is to fetch the latestCommitId among the enrolled namespaces
    /// When 3 keys are inserted into server:
    /// key1.wavi@alice - CommitId: 1
    /// key2.buzz@alice - CommitId: 2
    /// key3.atmosphere@alice - CommitId: 3
    /// and if only 'wavi' and 'buzz' are enrolled, return commitId: 2
    test(
        'A test to verify stats verb returns highest commitId among enrolled namespace',
        () async {
      String randomId = Uuid().v4();
      String enrollRequest =
          'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap["encryptedDefaultEncPrivateKey"]}","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap["encryptedSelfEncKey"]}"}';
      await firstAtSignConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await firstAtSignConnection.authenticateConnection();
      await firstAtSignConnection.sendRequestToServer(enrollRequest);
      await firstAtSignConnection.sendRequestToServer('stats:3');

      await firstAtSignConnection.sendRequestToServer(
          'update:$secondAtSign:phone-$randomId.wavi$firstAtSign random-value');
      String commitIdOfLastEnrolledKey =
          await firstAtSignConnection.sendRequestToServer(
              'update:$secondAtSign:mobile-$randomId.buzz$firstAtSign random-value');
      commitIdOfLastEnrolledKey =
          commitIdOfLastEnrolledKey.replaceAll('data:', '').trim();
      // Key which has un-enrolled namespace
      await firstAtSignConnection.sendRequestToServer(
          'update:$secondAtSign:contact-$randomId.atmosphere$firstAtSign random-value');

      await firstAtSignConnection.close();
      await firstAtSignConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.apkam,
          enrollmentId: enrollmentId,
          privateKey: keys.privateKey);

      String lastCommitIdAmongEnrolledNamespace =
          await firstAtSignConnection.sendRequestToServer('stats:3');
      lastCommitIdAmongEnrolledNamespace = jsonDecode(
              lastCommitIdAmongEnrolledNamespace.replaceAll('data:', ''))[0]
          ['value'];
      expect(
          int.parse(lastCommitIdAmongEnrolledNamespace) >=
              int.parse(commitIdOfLastEnrolledKey),
          true);
    });
  });

  group('Group of tests to validate listing of enrollments', () {
    List<String> enrollmentIds = [];
    /// The keypair each of them was created with, in the same order.
    List<ApkamKeys> enrollmentKeys = [];

    /// The setUpAll() will create five random enrollment requests and store each
    /// of the enrollmentId's in [enrollmentIds]
    ///
    /// Each of the tests in this group will approve/deny/revoke a certain
    /// enrollmentId present in [enrollmentIds] and will validate through
    /// enroll:list using appropriate filter, such that the enrollment requests
    /// with specified enrollment status are returned
    setUpAll(() async {
      // create five enrollment requests
      for (int i = 0; i < 5; i++) {
        await firstAtSignConnection.initiateConnectionWithListener(
            firstAtSign, firstAtSignHost, firstAtSignPort);
        await firstAtSignConnection.authenticateConnection();
        String otp = await firstAtSignConnection.sendRequestToServer('otp:get');
        otp = otp.replaceFirst('data:', '');
        await firstAtSignConnection.close();
        // Close the connection and create a new connection and send an
        // enrollment request on an unauthenticated connection.
        await firstAtSignConnection.initiateConnectionWithListener(
            firstAtSign, firstAtSignHost, firstAtSignPort);
        await firstAtSignConnection.sendFrom();
        ApkamKeys keys = mintApkamKeys();
        String enrollRequest =
            'enroll:request:{"appName":"test_app-${Uuid().v4().hashCode}","deviceName":"test_device","namespaces":{"filter_test":"rw"},"otp":"$otp","apkamPublicKey":"${keys.publicKey}","encryptedAPKAMSymmetricKey" : "${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}';
        String enrollmentResponse =
            await firstAtSignConnection.sendRequestToServer(enrollRequest);
        enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
        String enrollmentId = jsonDecode(enrollmentResponse)['enrollmentId'];
        enrollmentIds.add(enrollmentId.trim());
        enrollmentKeys.add(keys);
        await firstAtSignConnection.close();
      }
    });

    Map<String, dynamic> readServerResponseAndConvertToMap(String data) {
      data = data.replaceFirst('data:', '');
      return jsonDecode(data);
    }

    test('validate filtering of enrollment requests - case approved', () async {
      await firstAtSignConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await firstAtSignConnection.authenticateConnection();
      String enrollListApprovedCommand =
          'enroll:list:{"enrollmentStatusFilter":["approved"]}';

      // approve first and second enrollment request in enrollmentIds list
      await firstAtSignConnection.sendRequestToServer(
          'enroll:approve:{"enrollmentId":"${enrollmentIds[0]}","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap["encryptedDefaultEncPrivateKey"]}","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap["encryptedSelfEncKey"]}"}');
      await firstAtSignConnection.sendRequestToServer(
          'enroll:approve:{"enrollmentId":"${enrollmentIds[1]}","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap["encryptedDefaultEncPrivateKey"]}","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap["encryptedSelfEncKey"]}"}');

      // again, fetch approved enrollment requests
      Map<String, dynamic> enrollmentRequestsMap =
          readServerResponseAndConvertToMap(await firstAtSignConnection
              .sendRequestToServer(enrollListApprovedCommand));

      assert(enrollmentRequestsMap.toString().contains(enrollmentIds[0]));
      assert(enrollmentRequestsMap.toString().contains(enrollmentIds[1]));
      enrollmentRequestsMap.forEach((key, value) {
        expect(value['status'], 'approved');
      });
    });

    test('validate filtering of enrollment requests - case revoked', () async {
      await firstAtSignConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await firstAtSignConnection.authenticateConnection();
      String enrollListRevokedCommand =
          'enroll:list:{"enrollmentStatusFilter":["revoked"]}';

      // approve and then revoke third enrollment request in enrollmentIds list
      await firstAtSignConnection.sendRequestToServer(
          'enroll:approve:{"enrollmentId":"${enrollmentIds[2]}","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap["encryptedDefaultEncPrivateKey"]}","encryptedDefaultSelfEncryptionKey": "${apkamEncryptedKeysMap["encryptedSelfEncKey"]}"}');
      // authenticate using enrollmentIds[2]
      OutboundConnectionFactory tempSocketConnection =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      String authResponse = await tempSocketConnection.authenticateConnection(
          authType: AuthType.apkam,
          enrollmentId: enrollmentIds[2],
          privateKey: enrollmentKeys[2].privateKey);
      expect(authResponse.trim(), 'data:success');
      // get number of inbound connections before revoke
      var inboundConnectionResult =
          await firstAtSignConnection.sendRequestToServer("stats:1");
      inboundConnectionResult =
          inboundConnectionResult.replaceFirst('data:', '');
      int numberOfInboundConnectionsBeforeRevoke =
          int.parse(jsonDecode(inboundConnectionResult)[0]['value']);
      await firstAtSignConnection.sendRequestToServer(
          'enroll:revoke:{"enrollmentId":"${enrollmentIds[2]}"}');
      // get number of inbound connections after revoke
      inboundConnectionResult =
          await firstAtSignConnection.sendRequestToServer("stats:1");
      inboundConnectionResult =
          inboundConnectionResult.replaceFirst('data:', '');
      int numberOfInboundConnectionsAfterRevoke =
          int.parse(jsonDecode(inboundConnectionResult)[0]['value']);
      expect(numberOfInboundConnectionsAfterRevoke,
          numberOfInboundConnectionsBeforeRevoke - 1);

      // again, fetch revoked enrollment requests
      Map<String, dynamic> enrollmentRequestsMap =
          readServerResponseAndConvertToMap(await firstAtSignConnection
              .sendRequestToServer(enrollListRevokedCommand));
      assert(enrollmentRequestsMap.toString().contains(enrollmentIds[2]));
      enrollmentRequestsMap.forEach((key, value) {
        expect(value['status'], 'revoked');
      });
    });

    test('validate filtering of enrollment requests - case denied', () async {
      await firstAtSignConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await firstAtSignConnection.authenticateConnection();
      String enrollListDeniedCommand =
          'enroll:list:{"enrollmentStatusFilter":["denied"]}';

      // deny fourth and fifth enrollment request in enrollmentIds list
      await firstAtSignConnection.sendRequestToServer(
          'enroll:deny:{"enrollmentId":"${enrollmentIds[3]}"}');
      await firstAtSignConnection.sendRequestToServer(
          'enroll:deny:{"enrollmentId":"${enrollmentIds[4]}"}');

      // again, fetch denied enrollment requests
      Map<String, dynamic> enrollmentRequestsMap =
          readServerResponseAndConvertToMap(await firstAtSignConnection
              .sendRequestToServer(enrollListDeniedCommand));
      assert(enrollmentRequestsMap.toString().contains(enrollmentIds[3]));
      assert(enrollmentRequestsMap.toString().contains(enrollmentIds[4]));
      enrollmentRequestsMap.forEach((key, value) {
        expect(value['status'], 'denied');
      });
    });

    test('validate filtering of enrollment requests - case pending', () async {
      await firstAtSignConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await firstAtSignConnection.authenticateConnection();
      String enrollListDeniedCommand =
          'enroll:list:{"enrollmentStatusFilter":["pending"]}';
      // fetch pending enrollment requests
      Map<String, dynamic> enrollmentRequestsMap =
          readServerResponseAndConvertToMap(await firstAtSignConnection
              .sendRequestToServer(enrollListDeniedCommand));

      enrollmentRequestsMap.forEach((key, value) {
        expect(value['status'], 'pending');
      });
    });
  });

  group(
      'A group of tests validating client authorizations for enrollment operations',
      () {
    test(
        'A test to assert that an authenticated connection without namespace authorization cannot approve-deny requests for that namespace',
        () async {
      // Fetch OTP.
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String otp = await firstAtSignConnection.sendRequestToServer('otp:get');
      otp = otp.replaceAll('data:', '');
      // A second OTP from this full-privilege connection, for the buzz
      // request below.
      String buzzOtp =
          await firstAtSignConnection.sendRequestToServer('otp:get');
      buzzOtp = buzzOtp.replaceAll('data:', '');

      // Submit an enrollment request from an un-authenticated connection
      OutboundConnectionFactory unAuthenticatedConnection =
          OutboundConnectionFactory();
      await unAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      ApkamKeys keys = mintApkamKeys();
      String enrollmentResponse =
          await unAuthenticatedConnection.sendRequestToServer(
              'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw","__manage":"rw"},"otp":"$otp","apkamPublicKey":"${keys.publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}');
      enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
      String enrollmentId = jsonDecode(enrollmentResponse)['enrollmentId'];
      expect(jsonDecode(enrollmentResponse)['status'], 'pending');

      // Approve enrollment with a PKAM Authenticated connection
      String approveEnrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}"}');
      approveEnrollmentResponse =
          approveEnrollmentResponse.replaceAll('data:', '');
      expect(jsonDecode(approveEnrollmentResponse)['status'], 'approved');
      firstAtSignConnection.close();

      // Perform APKAM authentication with approved enrollment-id
      OutboundConnectionFactory enrollmentAuthenticatedConnection =
          OutboundConnectionFactory();
      await enrollmentAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      String authResponse =
          await enrollmentAuthenticatedConnection.authenticateConnection(
              authType: AuthType.apkam,
              enrollmentId: enrollmentId,
              privateKey: keys.privateKey);
      expect(authResponse, 'data:success');

      // An OTP from the wavi enrollment cannot ask for buzz, which that
      // enrollment does not hold.
      otp = await enrollmentAuthenticatedConnection
          .sendRequestToServer('otp:get');
      otp = otp.replaceAll('data:', '');

      await unAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      enrollmentResponse = await unAuthenticatedConnection.sendRequestToServer(
          'enroll:request:{"appName":"buzz","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"buzz":"rw"},"otp":"$otp","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}');
      expect(enrollmentResponse, startsWith('error:AT0009'));

      // Submit the buzz request with the full-privilege connection's OTP
      await unAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      enrollmentResponse = await unAuthenticatedConnection.sendRequestToServer(
          'enroll:request:{"appName":"buzz","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"buzz":"rw"},"otp":"$buzzOtp","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}');
      enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
      String secondEnrollmentId =
          jsonDecode(enrollmentResponse)['enrollmentId'];
      expect(jsonDecode(enrollmentResponse)['status'], 'pending');

      // Approve enrollment with APKAM authenticated connection
      var response = await enrollmentAuthenticatedConnection.sendRequestToServer(
          'enroll:approve:{"enrollmentId":"$secondEnrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}"}');
      response = response.replaceAll('error:', '');
      expect(jsonDecode(response)['errorDescription'],
          'UnAuthorized client in request : Failed to approve enrollment id: $secondEnrollmentId. Client is not authorized for namespaces in the enrollment request');

      // Authenticate the connection again with APKAM
      await enrollmentAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      authResponse =
          await enrollmentAuthenticatedConnection.authenticateConnection(
              authType: AuthType.apkam,
              enrollmentId: enrollmentId,
              privateKey: keys.privateKey);
      expect(authResponse, 'data:success');
      // Deny enrollment with APKAM authenticated connection
      response = await enrollmentAuthenticatedConnection.sendRequestToServer(
          'enroll:deny:{"enrollmentId":"$secondEnrollmentId"}');
      response = response.replaceAll('error:', '');
      expect(jsonDecode(response)['errorDescription'],
          'UnAuthorized client in request : Failed to deny enrollment id: $secondEnrollmentId. Client is not authorized for namespaces in the enrollment request');
    });

    test(
        'A test to assert that an authenticated connection without namespace authorization cannot revoke request for that namespace',
        () async {
      // Fetch OTP.
      await firstAtSignConnection.authenticateConnection();
      String otp = await firstAtSignConnection.sendRequestToServer('otp:get');
      otp = otp.replaceAll('data:', '');

      // Submit an enrollment request from an un-authenticated connection
      OutboundConnectionFactory unAuthenticatedConnection =
          OutboundConnectionFactory();
      await unAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      ApkamKeys keys = mintApkamKeys();
      String enrollmentResponse =
          await unAuthenticatedConnection.sendRequestToServer(
              'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw","__manage":"rw"},"otp":"$otp","apkamPublicKey":"${keys.publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}');
      enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
      String enrollmentId = jsonDecode(enrollmentResponse)['enrollmentId'];
      expect(jsonDecode(enrollmentResponse)['status'], 'pending');

      // Approve enrollment with a PKAM Authenticated connection
      String approveEnrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}"}');
      approveEnrollmentResponse =
          approveEnrollmentResponse.replaceAll('data:', '');
      expect(jsonDecode(approveEnrollmentResponse)['status'], 'approved');

      // Perform APKAM authentication with approved enrollment-id
      OutboundConnectionFactory enrollmentAuthenticatedConnection =
          OutboundConnectionFactory();
      await enrollmentAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      String authResponse =
          await enrollmentAuthenticatedConnection.authenticateConnection(
              authType: AuthType.apkam,
              enrollmentId: enrollmentId,
              privateKey: keys.privateKey);
      expect(authResponse, 'data:success');

      // Fetch an OTP from the full-privilege connection and submit another
      // enrollment request: an OTP from the wavi enrollment cannot ask for
      // buzz, which it does not hold.
      otp = await firstAtSignConnection.sendRequestToServer('otp:get');
      otp = otp.replaceAll('data:', '');

      await unAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      enrollmentResponse = await unAuthenticatedConnection.sendRequestToServer(
          'enroll:request:{"appName":"buzz","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"buzz":"rw"},"otp":"$otp","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}');
      enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
      enrollmentId = jsonDecode(enrollmentResponse)['enrollmentId'];
      expect(jsonDecode(enrollmentResponse)['status'], 'pending');

      // Approve enrollment with PKAM authenticated connection
      var response = await firstAtSignConnection.sendRequestToServer(
          'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}"}');
      response = response.replaceAll('data:', '');
      expect(jsonDecode(response)['status'], 'approved');

      // Revoke enrollment with APKAM authenticated connection
      response = await enrollmentAuthenticatedConnection.sendRequestToServer(
          'enroll:revoke:{"enrollmentId":"$enrollmentId"}');
      response = response.replaceAll('error:', '');
      expect(jsonDecode(response)['errorDescription'],
          'UnAuthorized client in request : Failed to revoke enrollment id: $enrollmentId. Client is not authorized for namespaces in the enrollment request');
    });
  });

  group('A group of tests related to APKAM keys auto expiry', () {
    test('A test to verify apkam authentication fails with expired apkam keys',
        () async {
      // Fetch OTP.
      await firstAtSignConnection.authenticateConnection();
      String otp = await firstAtSignConnection.sendRequestToServer('otp:get');
      otp = otp.replaceAll('data:', '');

      // Submit an enrollment request from an un-authenticated connection
      OutboundConnectionFactory unAuthenticatedConnection =
          OutboundConnectionFactory();
      await unAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      ApkamKeys keys = mintApkamKeys();
      String enrollmentResponse =
          await unAuthenticatedConnection.sendRequestToServer(
              'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw","__manage":"rw"},"otp":"$otp","apkamPublicKey":"${keys.publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}","apkamKeysExpiryInMillis":1}');
      enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
      String enrollmentId = jsonDecode(enrollmentResponse)['enrollmentId'];
      expect(jsonDecode(enrollmentResponse)['status'], 'pending');

      // Approve enrollment with a PKAM Authenticated connection
      String approveEnrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}"}');
      approveEnrollmentResponse =
          approveEnrollmentResponse.replaceAll('data:', '');
      expect(jsonDecode(approveEnrollmentResponse)['status'], 'approved');

      // Perform APKAM authentication with approved enrollment-id
      OutboundConnectionFactory enrollmentAuthenticatedConnection =
          OutboundConnectionFactory();
      await enrollmentAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      String authResponse =
          await enrollmentAuthenticatedConnection.authenticateConnection(
              authType: AuthType.apkam,
              enrollmentId: enrollmentId,
              privateKey: keys.privateKey);
      expect(authResponse,
          'error:AT0028:enrollment_id: $enrollmentId is expired or invalid');

      await unAuthenticatedConnection.close();
      await enrollmentAuthenticatedConnection.close();
    });

    test('A test to verify connection closes when apkam keys expire', () async {
      // Fetch OTP.
      await firstAtSignConnection.authenticateConnection();
      String otp = await firstAtSignConnection.sendRequestToServer('otp:get');
      otp = otp.replaceAll('data:', '');

      // Submit an enrollment request from an un-authenticated connection
      OutboundConnectionFactory unAuthenticatedConnection =
          OutboundConnectionFactory();
      await unAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      ApkamKeys keys = mintApkamKeys();
      String enrollmentResponse =
          await unAuthenticatedConnection.sendRequestToServer('enroll:request:{'
              '"appName":"wavi"'
              ',"deviceName":"pixel-${Uuid().v4().hashCode}"'
              ',"namespaces":{"wavi":"rw","__manage":"rw"}'
              ',"otp":"$otp"'
              ',"apkamPublicKey":"${keys.publicKey}"'
              ',"encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"'
              ',"apkamKeysExpiryInMillis":2500}');
      enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
      String enrollmentId = jsonDecode(enrollmentResponse)['enrollmentId'];
      expect(jsonDecode(enrollmentResponse)['status'], 'pending');
      await unAuthenticatedConnection.close();

      // Approve enrollment with a PKAM Authenticated connection
      String approveEnrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(
              'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}"}');
      approveEnrollmentResponse =
          approveEnrollmentResponse.replaceAll('data:', '');
      expect(jsonDecode(approveEnrollmentResponse)['status'], 'approved');

      // Perform APKAM authentication with approved enrollment-id
      OutboundConnectionFactory enrollmentAuthenticatedConnection =
          OutboundConnectionFactory();
      await enrollmentAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      String authResponse =
          await enrollmentAuthenticatedConnection.authenticateConnection(
              authType: AuthType.apkam,
              enrollmentId: enrollmentId,
              privateKey: keys.privateKey);
      expect(authResponse, 'data:success');

      await Future.delayed(Duration(seconds: 3), () async {
        expect(
            await enrollmentAuthenticatedConnection.sendRequestToServer('scan'),
            'error:AT0028:The enrollment id: $enrollmentId is expired.'
            ' Closing the connection');
        await expectLater(
            () => enrollmentAuthenticatedConnection.sendRequestToServer('scan'),
            throwsA(isA<ConnectionInvalidException>()));
      });

      await enrollmentAuthenticatedConnection.close();
      // Waits for 1 minute for the APKAM keys to expire.
      // A timeout duration of 2 minutes has been added to prevent the test from exiting prematurely.
    }, timeout: Timeout(Duration(minutes: 2)));
  });

  group('tests to validate enroll delete', () {
    test('delete an denied enrollment', () async {
      // Send an enrollment request on the authenticated connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String otp = await firstAtSignConnection.sendRequestToServer('otp:get');
      otp = otp.replaceFirst('data:', '');
      await firstAtSignConnection.close();

      // Submit an enrollment request from an un-authenticated connection
      OutboundConnectionFactory unAuthenticatedConnection =
          OutboundConnectionFactory();
      await unAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      String enrollRequest =
          'enroll:request:{"appName":"wavi","otp":"$otp","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}';
      var enrollmentResponse =
          await unAuthenticatedConnection.sendRequestToServer(enrollRequest);
      Map jsonDecodedResponse =
          jsonDecode(enrollmentResponse.replaceAll('data:', ''));
      String? enrollmentId = jsonDecodedResponse['enrollmentId'];
      expect(jsonDecodedResponse['status'], 'pending');
      assert(enrollmentId != null);
      await unAuthenticatedConnection.close();

      // create a new cram authenticated connection
      OutboundConnectionFactory secondAuthenticatedConnection =
          OutboundConnectionFactory();
      await secondAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await secondAuthenticatedConnection.authenticateConnection(
          authType: AuthType.cram);

      // deny the above created enrollment
      String denyCommand = 'enroll:deny:{"enrollmentId":"$enrollmentId"}';
      enrollmentResponse =
          await secondAuthenticatedConnection.sendRequestToServer(denyCommand);
      jsonDecodedResponse =
          jsonDecode(enrollmentResponse.replaceFirst('data:', ""));
      expect(jsonDecodedResponse['status'], 'denied');

      // now try to delete the denied enrollment
      String deleteEnrollmentCommand =
          'enroll:delete:{"enrollmentId":"$enrollmentId"}';
      String enrollDenyResponse = await secondAuthenticatedConnection
          .sendRequestToServer(deleteEnrollmentCommand);
      print(enrollDenyResponse);
      jsonDecodedResponse =
          jsonDecode(enrollDenyResponse.replaceFirst('data:', ''));
      expect(jsonDecodedResponse['status'], 'deleted');
      expect(jsonDecodedResponse['enrollmentId'], enrollmentId);
    });

    test('delete an revoked enrollment', () async {
      // Send an enrollment request on the authenticated connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String otp = await firstAtSignConnection.sendRequestToServer('otp:get');
      otp = otp.replaceFirst('data:', '');
      await firstAtSignConnection.close();

      // Submit an enrollment request from an un-authenticated connection
      OutboundConnectionFactory unAuthenticatedConnection =
          OutboundConnectionFactory();
      await unAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      String enrollRequest =
          'enroll:request:{"appName":"wavi","otp":"$otp","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}';
      var enrollmentResponse =
          await unAuthenticatedConnection.sendRequestToServer(enrollRequest);
      Map jsonDecodedResponse =
          jsonDecode(enrollmentResponse.replaceAll('data:', ''));
      String? enrollmentId = jsonDecodedResponse['enrollmentId'];
      expect(jsonDecodedResponse['status'], 'pending');
      assert(enrollmentId != null);
      await unAuthenticatedConnection.close();

      // create a new cram authenticated connection
      OutboundConnectionFactory secondAuthenticatedConnection =
          OutboundConnectionFactory();
      await secondAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await secondAuthenticatedConnection.authenticateConnection(
          authType: AuthType.cram);

      // approve the above created enrollment
      String approveCommand =
          'enroll:approve:{"enrollmentId":"$enrollmentId","encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncryptionPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}';
      enrollmentResponse = await secondAuthenticatedConnection
          .sendRequestToServer(approveCommand);

      // Scan to verify the enrollment key, default private and self encryption keys are created.
      String scan = 'scan $enrollmentId';
      enrollmentResponse =
          await secondAuthenticatedConnection.sendRequestToServer(scan);
      enrollmentResponse =
          await secondAuthenticatedConnection.sendRequestToServer(scan);
      enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
      List enrollmentList = jsonDecode(enrollmentResponse);
      expect(enrollmentList.length, 3);
      expect(
          enrollmentList.contains(
              '$enrollmentId.default_enc_private_key.__manage$firstAtSign'),
          true);
      expect(
          enrollmentList.contains(
              '$enrollmentId.default_self_enc_key.__manage$firstAtSign'),
          true);
      expect(
          enrollmentList
              .contains('$enrollmentId.new.enrollments.__manage$firstAtSign'),
          true);

      // Revoke the enrollment.
      String revokeCommand = 'enroll:revoke:{"enrollmentId":"$enrollmentId"}';
      enrollmentResponse = await secondAuthenticatedConnection
          .sendRequestToServer(revokeCommand);
      jsonDecodedResponse =
          jsonDecode(enrollmentResponse.replaceFirst('data:', ""));
      expect(jsonDecodedResponse['status'], 'revoked');

      // now try to delete the revoked enrollment
      String deleteEnrollmentCommand =
          'enroll:delete:{"enrollmentId":"$enrollmentId"}';
      String revokeEnrollmentResponse = await secondAuthenticatedConnection
          .sendRequestToServer(deleteEnrollmentCommand);
      revokeEnrollmentResponse =
          revokeEnrollmentResponse.replaceFirst('data:', '');
      jsonDecodedResponse = jsonDecode(revokeEnrollmentResponse);
      expect(jsonDecodedResponse['enrollmentId'], enrollmentId);
      expect(jsonDecodedResponse['status'], 'deleted');

      // Scan to verify the enrollment key, default private and self encryption keys are deleted.
      // Ensure no keys with the deleted enrollment exists.
      enrollmentResponse =
          await secondAuthenticatedConnection.sendRequestToServer(scan);
      enrollmentResponse = enrollmentResponse.replaceAll('data:', '');
      expect((jsonDecode(enrollmentResponse) as List).isEmpty, true);
    });

    test('negative test - delete an approved enrollment', () async {
      // Send an enrollment request on the authenticated connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String enrollRequest =
          'enroll:request:{"appName":"wavi","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"apkamPublicKey":"${mintApkamKeys().publicKey}"}';
      var enrollmentResponse =
          await firstAtSignConnection.sendRequestToServer(enrollRequest);
      String enrollmentId = jsonDecode(
          enrollmentResponse.replaceAll('data:', ''))['enrollmentId'];
      // try to delete the above enrollment through a cram authenticated connection
      String deleteEnrollmentCommand =
          'enroll:delete:{"enrollmentId":"$enrollmentId"}';
      String revokeEnrollmentResponse = await firstAtSignConnection
          .sendRequestToServer(deleteEnrollmentCommand);
      revokeEnrollmentResponse =
          revokeEnrollmentResponse.replaceFirst('error:', '');
      Map jsonDecodedResponse = jsonDecode(revokeEnrollmentResponse);
      expect(jsonDecodedResponse['errorCode'], 'AT0032');
      expect(
          jsonDecodedResponse['errorDescription'],
          'Illegal state exception : Failed to delete enrollment id: '
          '$enrollmentId | Cause: Cannot delete approved enrollments. '
          'Only denied and revoked enrollments can be deleted');
    });

    test('negative test - delete an pending enrollment', () async {
      // Send an enrollment request on the authenticated connection
      await firstAtSignConnection.authenticateConnection(
          authType: AuthType.cram);
      String otp = await firstAtSignConnection.sendRequestToServer('otp:get');
      otp = otp.replaceFirst('data:', '');
      await firstAtSignConnection.close();

      // Submit an enrollment request from an un-authenticated connection
      OutboundConnectionFactory unAuthenticatedConnection =
          OutboundConnectionFactory();
      await unAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await unAuthenticatedConnection.sendFrom();
      String enrollRequest =
          'enroll:request:{"appName":"wavi","otp":"$otp","deviceName":"pixel-${Uuid().v4().hashCode}","namespaces":{"wavi":"rw"},"encryptedDefaultEncryptionPrivateKey":"${apkamEncryptedKeysMap['encryptedDefaultEncPrivateKey']}","encryptedDefaultSelfEncryptionKey":"${apkamEncryptedKeysMap['encryptedSelfEncKey']}","apkamPublicKey":"${mintApkamKeys().publicKey}","encryptedAPKAMSymmetricKey":"${apkamEncryptedKeysMap['encryptedAPKAMSymmetricKey']}"}';
      var enrollmentResponse =
          await unAuthenticatedConnection.sendRequestToServer(enrollRequest);
      Map jsonDecodedResponse =
          jsonDecode(enrollmentResponse.replaceAll('data:', ''));
      String? enrollmentId = jsonDecodedResponse['enrollmentId'];
      expect(jsonDecodedResponse['status'], 'pending');
      assert(enrollmentId != null);
      await unAuthenticatedConnection.close();

      // create a cram  authenticated connection and delete the pending enrollment
      OutboundConnectionFactory secondAuthenticatedConnection =
          OutboundConnectionFactory();
      await secondAuthenticatedConnection.initiateConnectionWithListener(
          firstAtSign, firstAtSignHost, firstAtSignPort);
      await secondAuthenticatedConnection.authenticateConnection(
          authType: AuthType.cram);
      String deleteEnrollmentCommand =
          'enroll:delete:{"enrollmentId":"$enrollmentId"}';
      String revokeEnrollmentResponse = await secondAuthenticatedConnection
          .sendRequestToServer(deleteEnrollmentCommand);
      revokeEnrollmentResponse =
          revokeEnrollmentResponse.replaceFirst('error:', '');
      jsonDecodedResponse = jsonDecode(revokeEnrollmentResponse);
      expect(jsonDecodedResponse['errorCode'], 'AT0032');
      expect(
          jsonDecodedResponse['errorDescription'],
          'Illegal state exception : Failed to delete enrollment id: '
          '$enrollmentId | Cause: Cannot delete pending enrollments. '
          'Only denied and revoked enrollments can be deleted');
    });

    test(
        'A test to verify delete operation cannot be performed on an unauthenticated connection',
        () async {
      // using a dummy enrollId as the enrollId will NOT be validated for this test
      String enrollmentId = '023409340293-2342397-23423984729';
      OutboundConnectionFactory socketConnection2 =
          await OutboundConnectionFactory().initiateConnectionWithListener(
              firstAtSign, firstAtSignHost, firstAtSignPort);
      String deleteEnrollmentCommand =
          'enroll:delete:{"enrollmentId":"$enrollmentId"}';
      String revokeEnrollmentResponse =
          await socketConnection2.sendRequestToServer(deleteEnrollmentCommand);
      expect(revokeEnrollmentResponse.trim(),
          'error:AT0401-Exception: Command cannot be executed without auth');
    });
  });
}
