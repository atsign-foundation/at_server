import 'dart:convert';
import 'dart:io';

import 'package:at_demo_data/at_demo_data.dart' as at_demos;
import 'package:at_functional_test/connection/outbound_connection_wrapper.dart';
import 'package:at_functional_test/utils/apkam_keys.dart';
import 'package:at_functional_test/utils/encryption_util.dart';
import 'package:at_lookup/at_lookup.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

/// Catalogue: features/scan/scan_another_atsign.feature
///
/// @xavier plays @alice and @jeremy plays @bob.
void main() {
  const String xavier = '@xavier';
  const String jeremy = '@jeremy';
  const String rootDomain = 'vip.ve.atsign.zone';
  final int rootPort =
      int.tryParse(Platform.environment['VIRTUALENV_BASE_PORT'] ?? '') ?? 64;

  Future<OutboundConnectionFactory> connect(String atSign) async {
    final SecondaryAddress address =
        await CacheableSecondaryAddressFinder(rootDomain, rootPort)
            .findSecondary(atSign);
    final OutboundConnectionFactory client = await OutboundConnectionFactory()
        .initiateConnectionWithListener(atSign, address.host, address.port);
    addTearDown(client.close);
    return client;
  }

  Future<OutboundConnectionFactory> clientOf(String atSign, AuthType authType,
      {String enrollmentId = '', String? privateKey}) async {
    final OutboundConnectionFactory client = await connect(atSign);
    expect(
        (await client.authenticateConnection(
                authType: authType,
                enrollmentId: enrollmentId,
                privateKey: privateKey))
            .trim(),
        'data:success',
        reason: 'the client of $atSign must authenticate by ${authType.name}');
    return client;
  }

  Future<String> send(OutboundConnectionFactory client, String command) async =>
      (await client.sendRequestToServer(command)).trim();

  test('A client is listed the names it may look up', () async {
    final String id = Uuid().v4().substring(0, 8);
    final String inWavi = 'plan$id.wavi$jeremy';
    final String inBuzz = 'plan$id.buzz$jeremy';
    final jeremyClient = await clientOf(jeremy, AuthType.pkam);
    for (final String name in [inWavi, inBuzz]) {
      addTearDown(() => send(jeremyClient, 'delete:$xavier:$name'));
      expect(await send(jeremyClient, 'update:$xavier:$name lunch'),
          startsWith('data:'));
    }

    final cramClient = await clientOf(xavier, AuthType.cram);
    // NOTE an enroll:request sent on a CRAM connection is given `*`, so the
    // wavi enrollment is requested with an OTP and then approved.
    final String otp = await send(cramClient, 'otp:get');
    expect(otp, startsWith('data:'));
    final ApkamKeys keys = mintApkamKeys();
    final String symmetricKey = at_demos.apkamSymmetricKeyMap[xavier]!;
    final String requested = await send(
        await connect(xavier),
        'enroll:request:${jsonEncode({
              'appName': 'scan',
              'deviceName': 'device-$id',
              'namespaces': {'wavi': 'rw'},
              'otp': otp.substring('data:'.length),
              'apkamPublicKey': keys.publicKey,
              'encryptedAPKAMSymmetricKey': EncryptionUtil.encryptKey(
                  symmetricKey, at_demos.encryptionPublicKeyMap[xavier]!),
            })}');
    expect(requested, startsWith('data:'));
    final String enrollmentId =
        jsonDecode(requested.substring('data:'.length))['enrollmentId'];
    final String approved = await send(
        cramClient,
        'enroll:approve:${jsonEncode({
              'enrollmentId': enrollmentId,
              'encryptedDefaultEncryptionPrivateKey':
                  EncryptionUtil.encryptValue(
                      at_demos.encryptionPrivateKeyMap[xavier]!, symmetricKey),
              'encryptedDefaultSelfEncryptionKey': EncryptionUtil.encryptValue(
                  at_demos.aesKeyMap[xavier]!, symmetricKey),
            })}');
    expect(approved, startsWith('data:'));
    expect(
        jsonDecode(approved.substring('data:'.length))['status'], 'approved');
    final waviClient = await clientOf(xavier, AuthType.apkam,
        enrollmentId: enrollmentId, privateKey: keys.privateKey);

    Future<List> scan(OutboundConnectionFactory client) async {
      final String answer = await send(client, 'scan:$jeremy $id');
      expect(answer, startsWith('data:'));
      return jsonDecode(answer.substring('data:'.length));
    }

    expect(await scan(waviClient), [inWavi]);
    expect(await scan(cramClient), unorderedEquals([inWavi, inBuzz]));
  }, timeout: Timeout(Duration(minutes: 2)));
}
