import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

/// The scenarios of features/outbound/handshake_session_name.feature, with a
/// mock connection standing for @bob's atServer, and the form of a session
/// name that they rest on.
void main() {
  verbTestsSetUpLogging();

  const accepted = 'A session name of the issued form is accepted';
  const refused = 'An answer whose session name is not of the issued form ends'
      ' the handshake';
  const nameless = 'An answer that carries no session name ends the handshake';
  const wrongForm = 'is not of the form issued to';
  const uuid = '0a1b2c3d-1111-4222-8333-444455556666';
  final challenge = SecondaryUtil.buildBoundPolChallenge(bob);

  final sent = <String>[];
  late Map<String, String> recordsAtFrom;
  late bool proofStoredAtPol;

  Future<Map<String, String>> records() async => {
        for (final key in await (await keyValueStore.getKeys()).toList())
          key: jsonEncode((await keyValueStore.get(key))!.toJson()),
      };

  /// [proof] is what follows `data:proof:` in @bob's answer to `from:`.
  void bobAnswersFromWith(String proof) {
    when(() => mockOutboundConnection.write(any()))
        .thenAnswer((invocation) async {
      final String request = invocation.positionalArguments.first;
      sent.add(request);
      if (request == 'from:$alice\n') {
        recordsAtFrom = await records();
        socketOnDataFn(utf8.encode('data:proof:$proof\n@'));
      } else if (request == 'pol\n') {
        proofStoredAtPol =
            await keyValueStore.exists('public:${proof.split(':').first}');
        socketOnDataFn('$alice@'.codeUnits);
      } else {
        socketOnDataFn('error:AT0001-Mock : no answer\n$alice@'.codeUnits);
      }
    });
  }

  OutboundClient dialBob() => OutboundClient(inboundConnection, bob,
      mockSecondaryAddressFinder, true, mockOutboundConnectionFactory);

  Matcher handshakeFailure(Matcher message) =>
      throwsA(isA<ConnectionInvalidException>()
          .having((e) => e.message, 'message', message));

  /// Dials @bob and expects the handshake refused for [reason], with nothing
  /// signed, no pol sent, no record changed and the connection closed.
  Future<void> expectRefused(String reason) async {
    final refusal = handshakeFailure(contains(reason));
    final client = dialBob();
    await expectLater(client.connect(), refusal);

    expect(client.isHandShakeDone, false);
    verify(() => mockOutboundConnection.close());
    expect(sent, contains('from:$alice\n'));
    expect(sent, isNot(contains('pol\n')));
    expect(await records(), recordsAtFrom);

    atServer.signingKey = 'not a key';
    await expectLater(dialBob().connect(), refusal,
        reason: 'signing with this key fails, so the same refusal means that'
            ' nothing was signed');
  }

  for (final backend in [
    AtPersistenceBackendId.hive,
    AtPersistenceBackendId.sqlite,
  ]) {
    group('${backend.name}:', () {
      setUp(() async {
        // NOTE no test may reach the atDirectory.
        atServer.secondaryAddressFinder = MockSecondaryAddressFinder();
        await verbTestsSetUp(backend: backend);
        atServer.secondaryAddressFinder = mockSecondaryAddressFinder;
        sent.clear();
      });
      tearDown(() async => await verbTestsTearDown());

      test(accepted, () async {
        final sessionName = '${SecondaryUtil.makeSessionId()}$alice';
        bobAnswersFromWith('$sessionName:$challenge');

        expect(await dialBob().connect(), true);

        final proof = (await keyValueStore.get('public:$sessionName'))!;
        expect(
            bobServerSigningKeypair.publicKey.verifySHA256Signature(
                utf8.encode(challenge), base64Decode(proof.data!)),
            true);
        expect(proof.metaData!.ttl, 60000);
        expect(sent, contains('pol\n'));
        expect(proofStoredAtPol, true);
        expect(await records(), contains('public:$sessionName'),
            reason: 'the record listing shows a stored proof');
        verifyNever(() => mockOutboundConnection.close());
      });

      test('control: an accepted session name with an unusable signing key',
          () async {
        atServer.signingKey = 'not a key';
        bobAnswersFromWith('_$uuid$alice:$challenge');

        await expectLater(
            dialBob().connect(),
            handshakeFailure(allOf(
                contains('FormatException'), isNot(contains(wrongForm)))));
        expect(sent, isNot(contains('pol\n')));
      });

      for (final MapEntry(key: row, value: sessionName) in {
        'session1@alice': 'session1$alice',
        '_<a UUID>@bob': '_$uuid$bob',
        '_<a UUID>': '_$uuid',
        'x_<a UUID>@alice': 'x_$uuid$alice',
        '_<a UUID>@alice.wavi': '_$uuid$alice.wavi',
        '__<a UUID>@alice': '__$uuid$alice',
        '_<a UUID in capitals>@alice': '_${uuid.toUpperCase()}$alice',
        '(empty)': '',
      }.entries) {
        test('$refused: $row', () async {
          bobAnswersFromWith('$sessionName:$challenge');

          await expectRefused('$wrongForm $alice');
        });
      }

      test(nameless, () async {
        bobAnswersFromWith(challenge);

        await expectRefused(
            'the answer from $bob to from: does not carry a session name'
            ' and a challenge');
      });
    });
  }

  group('isSessionNameFor:', () {
    test('accepts an id from makeSessionId followed by the Atsign', () {
      expect(
          SecondaryUtil.isSessionNameFor(
              '${SecondaryUtil.makeSessionId()}$alice', alice),
          true);
    });

    test('reads the Atsign as text, not as a pattern', () {
      final atSign = '@a|b'.toAtsign();
      expect(SecondaryUtil.isSessionNameFor('_$uuid@a|b', atSign), true);
      expect(SecondaryUtil.isSessionNameFor('_$uuid@axb', atSign), false);
    });

    test('refuses anything between the id and the Atsign', () {
      for (final name in ['_${uuid}0$alice', '_$uuid$bob$alice']) {
        expect(SecondaryUtil.isSessionNameFor(name, alice), false,
            reason: name);
      }
    });
  });
}
