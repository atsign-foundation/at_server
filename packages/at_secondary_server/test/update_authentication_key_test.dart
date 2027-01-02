import 'package:at_secondary/src/enroll/enroll_datastore_value.dart';
import 'package:test/test.dart';

import 'client_auth_test_support.dart';
import 'enrollment_test_utils.dart';
import 'test_utils.dart';

/// Scenarios: features/enrollment/update_authentication_key.feature
void main() {
  verbTestsSetUpLogging();

  setUpAll(() async {
    await verbTestsSetUpAll();
  });

  final etu = ETU();

  setUp(() async {
    await verbTestsSetUp();
    await etu.init();
  });

  tearDown(() async {
    await verbTestsTearDown();
  });

  group('An enrollment may not move from a post-quantum key to a legacy one',
      () {
    for (final (row, mint, signingAlgo) in [
      ('RSA, rsa2048', ClientAuthKey.rsa, 'rsa2048'),
      ('ECC, ecc_secp256r1', ClientAuthKey.ecc, 'ecc_secp256r1'),
      (
        'RSA, a token the atServer does not know',
        ClientAuthKey.rsa,
        'an-unknown-algorithm'
      ),
    ]) {
      test(row, () async {
        final held = await ClientAuthKey.mlDsa65();
        final String e = await enrolledWith(etu, held, recordedAlgo: 'mldsa65');
        final connection = await connectionAs(e, held);

        final error = errorIn(await sendOver(
            etu.evh,
            await updateCommand(e, await mint(), signingAlgo: signingAlgo),
            connection));

        expect(error.code, 'AT0022');
        expect(
            error.description,
            endsWith('enroll:update cannot change a post-quantum '
                'apkamPublicKey to a legacy one'));
        final EnrollDataStoreValue record = await enMgr.getEnrollmentById(e);
        expect(record.apkamPublicKey, held.publicKey);
        expect(record.signingAlgo, 'mldsa65');
        await connectionAs(e, held);
      });
    }
  });

  group(
      'An enrollment may replace its key with one of the same kind or a '
      'stronger kind', () {
    for (final (row, mintHeld, mintNew) in [
      ('RSA, RSA', ClientAuthKey.rsa, ClientAuthKey.rsa),
      ('RSA, ML-DSA-65', ClientAuthKey.rsa, ClientAuthKey.mlDsa65),
      ('ML-DSA-65, ML-DSA-65', ClientAuthKey.mlDsa65, ClientAuthKey.mlDsa65),
    ]) {
      test(row, () async {
        final held = await mintHeld();
        final replacing = await mintNew();
        final String e = await enrolledWith(etu, held, recordedAlgo: held.algo);

        dataIn(await sendOver(etu.evh, await updateCommand(e, replacing),
            await connectionAs(e, held)));

        await connectionAs(e, replacing);
        final (_, answer) = await logIn(e, held);
        expect(errorIn(answer).code, 'AT0401',
            reason: 'the key the record held before no longer authenticates');
      });
    }
  });

  test('a legacy key is refused before the signature by it is checked',
      () async {
    final held = await ClientAuthKey.mlDsa65();
    final requested = await ClientAuthKey.rsa();
    final String e = await enrolledWith(etu, held, recordedAlgo: 'mldsa65');
    final String command = (await updateCommand(e, requested))
        .replaceFirst('"apkamPublicKeySignature":"', r'"ignored":"');
    expect(command, contains('"ignored"'),
        reason: 'precondition: the request carries no signature');

    final error = errorIn(
        await sendOver(etu.evh, command, await connectionAs(e, held)));

    expect(
        error.description, contains('cannot change a post-quantum apkamPublicKey'));
  });
}
