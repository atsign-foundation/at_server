import 'dart:collection';
import 'dart:convert';

import 'package:at_chops/at_chops.dart' show MlDsa65PureDartAlgo;
import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/verb/handler/cram_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/monitor_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/pkam_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart' show AtConnection, AuthType;
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'test_utils.dart';

/// Catalogue: features/authentication/failed_login_closes.feature
void main() {
  verbTestsSetUpLogging();

  const String challenge = 'a-per-connection-challenge';
  const String cramSecret = 'the-cram-secret';

  late dynamic keyPair;
  late _Connection connection;
  late int sessions;

  setUp(() async {
    await verbTestsSetUp();
    keyPair = await MlDsa65PureDartAlgo().generateKeyPair();
    await keyValueStore.put(
        AtConstants.atCramSecret, AtData()..data = cramSecret);
    connection = _Connection();
    sessions = 0;
  });

  tearDown(() async => await verbTestsTearDown());

  /// Writes an enrollment record holding [keyPair]'s public key, returning its
  /// id. Writing over an [id] already logged in with changes what the atServer
  /// reads for it.
  Future<String> enrollment(String state,
      {String? id, DateTime? expiresAt}) async {
    id ??= Uuid().v4();
    final AtData record = AtData()
      ..data = jsonEncode({
        'sessionId': '123',
        'appName': 'wavi',
        'deviceName': 'pixel',
        'namespaces': {'wavi': 'rw'},
        'apkamPublicKey': base64Encode(keyPair.publicKey),
        'signingAlgo': 'mldsa65',
        'requestType': 'newEnrollment',
        'approval': {'state': state},
      });
    if (expiresAt != null) {
      record.metaData = AtMetaData()..expiresAt = expiresAt;
    }
    await enMgr.put(id, record, EnrollmentStatus.values.byName(state));
    return id;
  }

  /// Stores the challenge a `from:` would, under a new session id.
  Future<String> from() async {
    final String sessionId = 'session-${sessions++}';
    connection.metadata.sessionID = sessionId;
    await keyValueStore.put(
        'private:$sessionId$alice', AtData()..data = challenge);
    return sessionId;
  }

  Future<String> pkamCommand(String? enrollmentId, {bool valid = true}) async {
    final String sessionId = connection.metadata.sessionID!;
    final List<int> signature = valid
        ? await MlDsa65PureDartAlgo().signBytes(
            utf8.encode('$sessionId$alice:$challenge'),
            secretKey: keyPair.secretKey)
        : utf8.encode('not a signature');
    final String id = enrollmentId == null ? '' : 'enrollmentId:$enrollmentId:';
    return 'pkam:signingAlgo:mldsa65:$id${base64Encode(signature)}';
  }

  Future<void> pkam(String command) =>
      PkamVerbHandler(keyValueStore).process(command, connection);

  Future<void> cram(String command) =>
      CramVerbHandler(keyValueStore, accessLog: atAccessLog)
          .process(command, connection);

  String cramCommand({bool valid = true}) {
    final String sessionId = connection.metadata.sessionID!;
    final Digest digest =
        sha512.convert(utf8.encode('$cramSecret$sessionId$alice:$challenge'));
    return 'cram:${valid ? digest : 'wrong'}';
  }

  Future<void> update() => UpdateVerbHandler(
        keyValueStore,
        statsNotificationService,
        notificationManager,
        alice,
      ).process('update:public:phone.wavi$alice 1', connection);

  Matcher refusedThenClosed(String code) =>
      equals([startsWith('error:$code'), _closed]);

  Matcher refusedAndOpen(String code) => equals([startsWith('error:$code')]);

  /// Logs [connection] in with pkam as an approved enrollment, returning its
  /// id, and forgets what was written.
  Future<String> loggedInWithPkam() async {
    final String e1 = await enrollment('approved');
    await from();
    await pkam(await pkamCommand(e1));
    expect(connection.events, [startsWith('data:success')],
        reason: 'precondition: logged in');
    connection.events.clear();
    return e1;
  }

  Future<void> loggedInWithCram() async {
    await from();
    await cram(cramCommand());
    expect(connection.events, [startsWith('data:success')],
        reason: 'precondition: logged in');
    connection.events.clear();
  }

  group('Given a connection that has not logged in', () {
    test(
        'when a pkam signature does not verify, then AT0401 is written and the '
        'connection closed', () async {
      final String e1 = await enrollment('approved');
      await from();

      await pkam(await pkamCommand(e1, valid: false));

      expect(connection.events, refusedThenClosed('AT0401'));
    });

    test(
        'when a pkam names an enrollment the atServer has none of, then AT0028 '
        'is written and the connection closed', () async {
      await from();

      await pkam(await pkamCommand(Uuid().v4()));

      expect(connection.events, refusedThenClosed('AT0028'));
    });

    for (final (String state, String code) in [
      ('denied', 'AT0025'),
      ('revoked', 'AT0027'),
    ]) {
      test(
          'when a pkam names an enrollment that is $state, then $code is '
          'written and the connection closed', () async {
        final String e1 = await enrollment(state);
        await from();

        await pkam(await pkamCommand(e1));

        expect(connection.events, refusedThenClosed(code));
      });
    }

    test(
        'when a pkam names an enrollment that has expired, then AT0028 is '
        'written and the connection closed', () async {
      final String e1 = await enrollment('approved',
          expiresAt: DateTime.now().subtract(Duration(seconds: 1)));
      await from();

      await pkam(await pkamCommand(e1));

      expect(connection.events, refusedThenClosed('AT0028'));
    });

    test(
        'when a pkam names an enrollment that is pending, then AT0026 is '
        'written and the connection stays open', () async {
      final String e1 = await enrollment('pending');
      await from();

      await pkam(await pkamCommand(e1));

      expect(connection.events, refusedAndOpen('AT0026'));
    });

    test(
        'when a pkam fails with an Error rather than an Exception, then it is '
        'answered and the connection closed', () async {
      await from();

      await _PkamRaisingAnError(keyValueStore)
          .process('pkam:c2lnbmF0dXJl', connection);

      expect(connection.events, refusedThenClosed('AT0010'));
    });

    test(
        'when pkam: is not well formed, then AT0003 is written and the '
        'connection closed', () async {
      await pkam('pkam:');

      expect(connection.events, refusedThenClosed('AT0003'));
    });

    test(
        'when writing the answer to a refusal thrown by a pkam fails, then the '
        'connection is still closed', () async {
      final String e1 = await enrollment('approved');
      await from();
      final String command = await pkamCommand(e1, valid: false);
      connection.failsWrites = true;

      await expectLater(pkam(command), throwsA(isA<AtIOException>()));

      expect(connection.events, [_closed]);
    });

    test(
        'when writing a refusal returned by a pkam fails, then the connection '
        'is still closed', () async {
      final String e1 = await enrollment('revoked');
      await from();
      final String command = await pkamCommand(e1);
      connection.failsWrites = true;

      await expectLater(pkam(command), throwsA(isA<AtIOException>()));

      expect(connection.events, [_closed]);
    });

    test(
        'when a pkam has no challenge to answer, then AT0401 is written and the '
        'connection closed', () async {
      final String e1 = await enrollment('approved');
      connection.metadata.sessionID = 'no-from';

      await pkam(await pkamCommand(e1));

      expect(connection.events, refusedThenClosed('AT0401'));
    });

    test(
        'when a cram carries the wrong digest, then AT0401 is written and the '
        'connection closed', () async {
      await from();

      await cram(cramCommand(valid: false));

      expect(connection.events, refusedThenClosed('AT0401'));
    });

    test(
        'when a cram arrives and the CRAM secret is gone, then AT0015 is '
        'written and the connection closed', () async {
      await keyValueStore.remove(AtConstants.atCramSecret);
      await from();

      await cram(cramCommand());

      expect(connection.events, refusedThenClosed('AT0015'));
    });

    test('when a valid pkam is sent, then the connection stays open', () async {
      await loggedInWithPkam();

      expect(connection.metadata.isClosed, isFalse);
    });

    test('when a valid cram is sent, then the connection stays open', () async {
      await loggedInWithCram();

      expect(connection.metadata.isClosed, isFalse);
    });
  });

  group('Given a connection that has logged in with pkam as e1', () {
    late String e1;

    setUp(() async => e1 = await loggedInWithPkam());

    test(
        'when a pkam signature does not verify, then AT0401 is written and the '
        'connection closed', () async {
      await from();

      await pkam(await pkamCommand(e1, valid: false));

      expect(connection.events, refusedThenClosed('AT0401'));
    });

    test(
        'when a pkam names a revoked enrollment, then AT0027 is written and the '
        'connection closed', () async {
      final String e2 = await enrollment('revoked');
      await from();

      await pkam(await pkamCommand(e2));

      expect(connection.events, refusedThenClosed('AT0027'));
    });

    test(
        'when a pkam names a pending enrollment, then AT0026 is written and the '
        'connection stays as it was', () async {
      final String e2 = await enrollment('pending');
      await from();

      await pkam(await pkamCommand(e2));

      expect(connection.events, refusedAndOpen('AT0026'));
      expect(connection.metadata.isAuthenticated, isTrue);
      expect(connection.metadata.enrollmentId, e1);
    });

    test(
        'when pkam: is not well formed, then AT0003 is written and the '
        'connection closed', () async {
      await pkam('pkam:');

      expect(connection.events, refusedThenClosed('AT0003'));
    });

    test(
        'when e1 has since come to read pending and it sends a pkam naming e1, '
        'then AT0028 is written and the connection closed', () async {
      await enrollment('pending', id: e1);
      await from();

      await pkam(await pkamCommand(e1));

      expect(connection.events, refusedThenClosed('AT0028'),
          reason: 'no operation leaves a connection holding a pending '
              'enrollment; this pins that the pending exception is never '
              "applied to the connection's own enrollment");
    });

    test(
        'when e1 has since been revoked and writing the refusal of an update '
        'fails, then the connection is still closed', () async {
      await enrollment('revoked', id: e1);
      connection.failsWrites = true;

      await expectLater(update(), throwsA(isA<AtIOException>()));

      expect(connection.events, [_closed]);
    });

    for (final (String ended, String code) in [
      ('revoked', 'AT0027'),
      ('expired', 'AT0028'),
    ]) {
      group('and e1 has since been $ended', () {
        setUp(() => ended == 'revoked'
            ? enrollment('revoked', id: e1)
            : enrollment('approved',
                id: e1,
                expiresAt: DateTime.now().subtract(Duration(seconds: 1))));

        test(
            'when it sends an update, then $code is written and the connection '
            'closed', () async {
          await update();

          expect(connection.events, refusedThenClosed(code));
        });

        test(
            'when it sends a pkam, then $code is written and the connection '
            'closed', () async {
          await from();

          await pkam(await pkamCommand(e1));

          expect(connection.events, refusedThenClosed(code));
        });

        test(
            'when it sends monitor, then $code is written and the connection '
            'closed', () async {
          await MonitorVerbHandler(keyValueStore, notificationManager)
              .process('monitor', connection);

          expect(connection.events, refusedThenClosed(code));
        });
      });
    }
  });

  group('Given a connection that has logged in with cram', () {
    setUp(loggedInWithCram);

    test(
        'when a pkam signature does not verify, then AT0401 is written and the '
        'connection closed', () async {
      final String e1 = await enrollment('approved');
      await from();

      await pkam(await pkamCommand(e1, valid: false));

      expect(connection.events, refusedThenClosed('AT0401'));
    });

    test(
        'when a cram carries the wrong digest, then AT0401 is written and the '
        'connection closed', () async {
      await from();

      await cram(cramCommand(valid: false));

      expect(connection.events, refusedThenClosed('AT0401'));
    });

    test(
        'when cram: is not well formed, then AT0003 is written and the '
        'connection closed', () async {
      expect(connection.metadata.authType, AuthType.cram);

      await cram('cram:');

      expect(connection.events, refusedThenClosed('AT0003'));
    });
  });
}

/// What [_Connection.events] records for the close.
const String _closed = '<closed>';

/// Records, in order, each line written to the connection and its close.
class _Connection extends DummyInboundConnection {
  final List<String> events = <String>[];

  /// Whether a write fails, recording nothing.
  bool failsWrites = false;

  @override
  Future<void> write(String data) async {
    if (failsWrites) {
      throw AtIOException('the write failed');
    }
    events.add(data);
  }

  @override
  Future<void> close() async {
    if (metadata.isClosed) {
      return;
    }
    events.add(_closed);
    metadata.isClosed = true;
  }
}

/// A pkam handler whose verb raises an [Error].
class _PkamRaisingAnError extends PkamVerbHandler {
  _PkamRaisingAnError(super.keyStore);

  @override
  Future<void> processVerb(Response response,
          HashMap<String, String?> verbParams, AtConnection atConnection) =>
      throw StateError('raised by the test');
}
