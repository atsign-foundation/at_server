import 'dart:convert';
import 'dart:typed_data';

import 'package:at_chops/at_chops.dart' show MlDsa65PureDartAlgo;
import 'package:at_functional_test/connection/outbound_connection_wrapper.dart';

/// Sends `from:` and then `pkam:` naming [enrollmentId] over [connection],
/// signing the challenge with the ML-DSA-65 [secretKey], and returns the
/// response to `pkam:`. With [tamper], the signature sent does not verify.
Future<String> authenticateWithMlDsa(OutboundConnectionFactory connection,
    String enrollmentId, Uint8List secretKey,
    {bool tamper = false}) async {
  final String challenge = (await connection.sendRequestToServer(
          'from:${connection.atSign}:clientConfig:'
          '${jsonEncode({'version': '3.0.57'})}'))
      .replaceAll('data:', '')
      .trim();
  Uint8List signature = await MlDsa65PureDartAlgo().signBytes(
      Uint8List.fromList(utf8.encode(challenge)),
      secretKey: secretKey);
  if (tamper) {
    signature = Uint8List.fromList(signature)..[0] ^= 0xff;
  }
  return (await connection.sendRequestToServer(
          'pkam:signingAlgo:mldsa65:enrollmentId:$enrollmentId:'
          '${base64Encode(signature)}'))
      .trim();
}
