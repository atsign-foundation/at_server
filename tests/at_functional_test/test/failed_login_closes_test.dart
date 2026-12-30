import 'dart:convert';
import 'dart:io';

import 'package:at_demo_data/at_demo_data.dart';
import 'package:at_functional_test/conf/config_util.dart';
import 'package:at_functional_test/connection/answer_reader.dart';
import 'package:at_functional_test/connection/outbound_connection_wrapper.dart';
import 'package:at_functional_test/utils/apkam_keys.dart';
import 'package:at_functional_test/utils/auth_utils.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'pol_peer.dart';

/// An enrollment's id and the keypair it was created with.
typedef _Enrollment = ({String id, ApkamKeys keys});

/// Catalogue: features/authentication/failed_login_closes.feature
///
/// The atSign whose CRAM secret a test deletes is one no other test in this
/// pack uses.
void main() {
  final String atSign =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignName'];
  final String host =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignUrl'];
  final int port =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignPort'];
  const String atSignWithoutSecret = '@denise';
  const String junk = 'bm90IGEgc2lnbmF0dXJl';

  /// A connection to the atServer at [toHost]:[toPort], destroyed at
  /// tear-down.
  Future<_Client> connect({String? toHost, int? toPort}) async {
    final SecureSocket socket =
        await SecureSocket.connect(toHost ?? host, toPort ?? port);
    addTearDown(socket.destroy);
    return _Client(socket, answersOf(socket));
  }

  /// The challenge a `from:` naming [name] on [c] is answered with.
  Future<String> challenge(_Client c, [String? name]) async {
    final String? answer = await c.request('from:${name ?? atSign}');
    expect(answer, startsWith('data:'));
    return answer!.substring('data:'.length);
  }

  /// A `pkam:` naming [enrollment], signed over a fresh challenge on [c].
  Future<String> apkam(_Client c, _Enrollment enrollment) async {
    final String signature = AuthenticationUtils.generatePKAMDigest(
        enrollment.keys.privateKey, await challenge(c));
    return 'pkam:enrollmentId:${enrollment.id}:$signature';
  }

  /// The `cram:` [name]'s secret answers a fresh challenge on [c] with.
  Future<String> cramOf(_Client c, [String? name]) async {
    final String digest = AuthenticationUtils.getCRAMDigest(
        name ?? atSign, await challenge(c, name));
    return 'cram:$digest';
  }

  Future<void> expectClosed(_Client c) async =>
      expect(await c.answer(), isNull, reason: 'the connection is closed');

  Future<void> expectOpen(_Client c) async =>
      expect(await c.request('noop:0'), 'data:ok');

  Future<void> expectRefusedThenClosed(
      _Client c, String command, String code) async {
    expect(await c.request(command), startsWith('error:$code'));
    await expectClosed(c);
  }

  /// A connection that has authenticated with cram, held by the helper
  /// library so that enrollments can be requested and decided.
  Future<OutboundConnectionFactory> owner() async {
    final OutboundConnectionFactory c = await OutboundConnectionFactory()
        .initiateConnectionWithListener(atSign, host, port);
    addTearDown(c.close);
    expect((await c.authenticateConnection(authType: AuthType.cram)).trim(),
        'data:success');
    return c;
  }

  Map<String, dynamic> json(String answer) {
    expect(answer, startsWith('data:'));
    return jsonDecode(answer.substring('data:'.length));
  }

  /// Approves the pending enrollment [id] over [admin].
  Future<void> approve(OutboundConnectionFactory admin, String id) async =>
      expect(
          json(await admin.sendRequestToServer('enroll:approve:${jsonEncode({
                'enrollmentId': id,
                'encryptedDefaultEncryptionPrivateKey': 'key',
                'encryptedDefaultSelfEncryptionKey': 'key',
              })}'))['status'],
          'approved');

  /// A fresh enrollment holding [namespaces], left [state]: pending, denied,
  /// approved or revoked. With [expiresInMillis], its keys last that long
  /// from its approval.
  Future<_Enrollment> enrollment(String state,
      {Map<String, String> namespaces = const {'wavi': 'rw'},
      int? expiresInMillis}) async {
    final OutboundConnectionFactory admin = await owner();
    final String otp = (await admin.sendRequestToServer('otp:get'))
        .replaceFirst('data:', '')
        .trim();
    // NOTE one enroll:request per connection: the rate limit is per
    // connection.
    final OutboundConnectionFactory requester =
        await OutboundConnectionFactory()
            .initiateConnectionWithListener(atSign, host, port);
    await requester.sendFrom();
    addTearDown(requester.close);
    final ApkamKeys keys = mintApkamKeys();
    final String run = Uuid().v4().substring(0, 8);
    final Map<String, dynamic> requested =
        json(await requester.sendRequestToServer('enroll:request:${jsonEncode({
          'appName': 'login-app-$run',
          'deviceName': 'login-dev-$run',
          'namespaces': namespaces,
          'otp': otp,
          'apkamPublicKey': keys.publicKey,
          'encryptedAPKAMSymmetricKey': 'key',
          if (expiresInMillis != null)
            'apkamKeysExpiryInMillis': expiresInMillis,
        })}'));
    final String id = requested['enrollmentId'];
    final _Enrollment made = (id: id, keys: keys);
    if (state == 'pending') return made;
    if (state == 'denied') {
      expect(
          json(await admin.sendRequestToServer(
              'enroll:deny:{"enrollmentId":"$id"}'))['status'],
          'denied');
      return made;
    }
    await approve(admin, id);
    if (state == 'revoked') {
      expect(
          json(await admin.sendRequestToServer(
              'enroll:revoke:{"enrollmentId":"$id"}'))['status'],
          'revoked');
    }
    return made;
  }

  Future<_Enrollment> expired() async {
    final _Enrollment made = await enrollment('approved', expiresInMillis: 1);
    await Future.delayed(const Duration(milliseconds: 100));
    return made;
  }

  Future<_Client> loggedInWithPkam(_Enrollment e1) async {
    final _Client c = await connect();
    expect(await c.request(await apkam(c, e1)), 'data:success');
    return c;
  }

  Future<_Client> loggedInWithCram() async {
    final _Client c = await connect();
    expect(await c.request(await cramOf(c)), 'data:success');
    return c;
  }

  group('A pkam the atServer refuses is answered and closes the connection',
      () {
    test('has not logged in, carries a signature that does not verify',
        () async {
      final _Client c = await connect();
      await challenge(c);

      await expectRefusedThenClosed(c, 'pkam:$junk', 'AT0401');
    });

    test('has not logged in, names an enrollment the atServer has none of',
        () async {
      final _Client c = await connect();
      await challenge(c);

      await expectRefusedThenClosed(
          c, 'pkam:enrollmentId:${Uuid().v4()}:$junk', 'AT0028');
    });

    for (final (String state, String code) in [
      ('denied', 'AT0025'),
      ('revoked', 'AT0027'),
    ]) {
      test('has not logged in, names an enrollment that was $state', () async {
        final _Enrollment e = await enrollment(state);
        final _Client c = await connect();

        await expectRefusedThenClosed(c, await apkam(c, e), code);
      });
    }

    test('has not logged in, names an enrollment that has expired', () async {
      final _Enrollment e = await expired();
      final _Client c = await connect();

      await expectRefusedThenClosed(c, await apkam(c, e), 'AT0028');
    });

    test(
        'has logged in with pkam as e1, carries a signature that does not '
        'verify', () async {
      final _Enrollment e1 = await enrollment('approved');
      final _Client c = await loggedInWithPkam(e1);
      await challenge(c);

      await expectRefusedThenClosed(
          c, 'pkam:enrollmentId:${e1.id}:$junk', 'AT0401');
    });

    test('has logged in with pkam as e1, names an enrollment that was revoked',
        () async {
      final _Enrollment e1 = await enrollment('approved');
      final _Enrollment e2 = await enrollment('revoked');
      final _Client c = await loggedInWithPkam(e1);

      await expectRefusedThenClosed(c, await apkam(c, e2), 'AT0027');
    });

    test('has logged in with cram, carries a signature that does not verify',
        () async {
      final _Client c = await loggedInWithCram();
      await challenge(c);

      await expectRefusedThenClosed(c, 'pkam:$junk', 'AT0401');
    });
  });

  test(
      'A pkam naming a pending enrollment is refused and leaves the '
      'connection open', () async {
    final _Enrollment e = await enrollment('pending');
    final _Client c = await connect();

    expect(await c.request(await apkam(c, e)), startsWith('error:AT0026'));

    await expectOpen(c);
  });

  test(
      'A pkam naming a pending enrollment can be sent again on its connection, '
      'and succeeds once the enrollment is approved', () async {
    final _Enrollment e = await enrollment('pending');
    final _Client c = await connect();
    final String pkam = await apkam(c, e);
    expect(await c.request(pkam), startsWith('error:AT0026'));

    await approve(await owner(), e.id);

    expect(await c.request(pkam), 'data:success');
  });

  test(
      'A pkam sent with no challenge to answer is refused and closes the '
      'connection', () async {
    final _Client c = await connect();

    await expectRefusedThenClosed(c, 'pkam:$junk', 'AT0401');
  });

  group('A cram the atServer refuses is answered and closes the connection',
      () {
    final String wrong = 'cram:${'0' * 128}';

    test('has not logged in, carries the wrong digest', () async {
      final _Client c = await connect();
      await challenge(c);

      await expectRefusedThenClosed(c, wrong, 'AT0401');
    });

    test('has logged in with cram, carries the wrong digest', () async {
      final _Client c = await loggedInWithCram();
      await challenge(c);

      await expectRefusedThenClosed(c, wrong, 'AT0401');
    });

    test("has not logged in, arrives when @alice's CRAM secret is gone",
        () async {
      final address = await addressOf(atSignWithoutSecret);
      Future<_Client> there() =>
          connect(toHost: address.host, toPort: address.port);
      final _Client activator = await there();
      expect(
          await activator.request(await cramOf(activator, atSignWithoutSecret)),
          'data:success',
          reason: 'needs a virtualenv in which $atSignWithoutSecret still has '
              'its CRAM secret');
      expect(await activator.request('delete:privatekey:at_secret'),
          startsWith('data:'));
      final _Client c = await there();

      await expectRefusedThenClosed(
          c, await cramOf(c, atSignWithoutSecret), 'AT0015');
    });
  });

  test(
      'A pkam or cram that is not well formed is answered and closes the '
      'connection, logged in or not', () async {
    final _Client c = await connect();
    final String signature = AuthenticationUtils.generatePKAMDigest(
        pkamPrivateKeyMap[atSign]!, await challenge(c));
    expect(await c.request('pkam:$signature'), 'data:success');

    await expectRefusedThenClosed(c, 'pkam:', 'AT0003');
  });

  test('A command sent behind a failed login is not run', () async {
    final _Enrollment e1 = await enrollment('approved');
    final _Enrollment revoked = await enrollment('revoked');
    final _Client c = await loggedInWithPkam(e1);
    final String run = Uuid().v4();
    expect(await c.request('update:public:before-$run.wavi$atSign 1'),
        startsWith('data:'),
        reason: 'precondition: this connection may write wavi');
    final String key = 'public:phone-$run.wavi$atSign';

    // NOTE one write, so the three commands reach the atServer together.
    c.socket.write('from:$atSign\n'
        'pkam:enrollmentId:${revoked.id}:$junk\n'
        'update:$key 1\n');

    expect(await c.answer(), startsWith('data:'), reason: 'to the from:');
    expect(await c.answer(), startsWith('error:AT0027'));
    await expectClosed(c);
    expect(await (await owner()).sendRequestToServer('llookup:$key'),
        allOf(startsWith('error:'), contains('AT0015')),
        reason: 'public:phone.wavi@alice still does not exist');
  });

  test('A login that succeeds leaves the connection open', () async {
    final _Enrollment e1 = await enrollment('approved');
    final _Client c = await loggedInWithPkam(e1);

    await expectOpen(c);
  });

  test(
      'A refusal of any other verb for want of a login leaves the connection '
      'open', () async {
    final _Client c = await connect();

    expect(await c.request('update:public:phone-${Uuid().v4()}.wavi$atSign 1'),
        startsWith('error:AT0401'));

    await expectOpen(c);
  });

  group(
      'A connection whose own enrollment is no longer approved is answered '
      'before it is closed', () {
    test('been revoked', () async {
      // NOTE revoking closes the enrollment's other connections at once, and
      // the revoking one only some seconds later, so e1 revokes itself.
      final _Enrollment e1 = await enrollment('approved',
          namespaces: {'__manage': 'rw', 'wavi': 'rw'});
      final _Client c = await loggedInWithPkam(e1);
      expect(await c.request('enroll:revoke:force:{"enrollmentId":"${e1.id}"}'),
          startsWith('data:'));

      await expectRefusedThenClosed(c, 'scan', 'AT0027');
    });

    test('expired', () async {
      final _Enrollment e1 =
          await enrollment('approved', expiresInMillis: 5000);
      final _Client c = await loggedInWithPkam(e1);
      await Future.delayed(const Duration(seconds: 6));

      await expectRefusedThenClosed(c, 'scan', 'AT0028');
    });
  });
}

/// A connection to an atServer, answered one line at a time.
class _Client {
  _Client(this.socket, this._next);

  final SecureSocket socket;
  final Future<String?> Function() _next;

  /// The next `data:` or `error:` line, or null once the atServer has closed
  /// the connection.
  Future<String?> answer() async {
    String? line;
    do {
      line = await _next();
    } while (isPrompt(line));
    return line;
  }

  /// Sends [command] and answers its [answer].
  Future<String?> request(String command) {
    socket.write('$command\n');
    return answer();
  }
}
