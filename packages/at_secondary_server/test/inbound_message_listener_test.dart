import 'dart:async';
import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/inbound/connection_util.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/connection/inbound/inbound_message_listener.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/exception/http_request_without_alpn_exception.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_utils/at_logger.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'test_utils.dart';

StreamController<String> sc = StreamController<String>();

Future<void> callback(String value, InboundConnection connection) async {
  sc.add(value);
}

/// A connection that says when it is closed.
class _ClosableConnection extends FakeInboundConnection {
  _ClosableConnection(InboundConnectionMetadata metadata)
      : super(FakeSocket(), metadata);

  final Completer<void> _closed = Completer<void>();

  /// Completes once the server-side code has closed this connection.
  Future<void> get closed => _closed.future.timeout(const Duration(seconds: 5));

  @override
  Future<void> close() async {
    await super.close();
    if (!_closed.isCompleted) {
      _closed.complete();
    }
  }
}

/// A connection that cannot be written to.
class _UnwritableConnection extends _ClosableConnection {
  _UnwritableConnection() : super(InboundConnectionMetadata());

  @override
  Future<void> write(String data) async =>
      throw ConnectionInvalidException('not taking writes');
}

/// A connection whose writes never finish.
class _BlockedConnection extends _ClosableConnection {
  _BlockedConnection() : super(InboundConnectionMetadata());

  @override
  Future<void> write(String data) {
    writes.add(data);
    return Completer<void>().future;
  }
}

/// Counts the whole-buffer copies [StreamableByteBuffer.getData] makes.
class _CopyCountingBuffer extends StreamableByteBuffer {
  int copies = 0;

  @override
  List<int> getData() {
    copies++;
    return super.getData();
  }
}

void _expectCommandsToValidate(
  List<String> commands,
  InboundConnection connection,
) {
  for (final command in commands) {
    expect(
      () => InboundCommandValidator.validate(
        utf8.encode(command).toList(),
        connection,
      ),
      returnsNormally,
      reason: 'Expected valid command: $command',
    );
  }
}

void _expectCommandsToRequireAuth(
  List<String> commands,
  InboundConnection connection,
) {
  for (final command in commands) {
    expect(
      () => InboundCommandValidator.validate(
        utf8.encode(command).toList(),
        connection,
      ),
      throwsA(isA<UnAuthenticatedException>()),
      reason: 'Expected auth-required command: $command',
    );
  }
}

void main() async {
  late FakeSocket socket;
  late InboundConnection connection;
  late FakeInboundConnection fakeConnection;

  late InboundConnectionMetadata authenticatedMetadata;
  late InboundConnectionMetadata unAuthenticatedMetadata;

  setUpAll(() {
    verbTestsSetUpLogging();
    authenticatedMetadata = InboundConnectionMetadata()..isAuthenticated = true;
    unAuthenticatedMetadata = InboundConnectionMetadata();
  });

  setUp(() async {
    sc = StreamController<String>();
    socket = FakeSocket();
    connection = MockInboundConnection();
    fakeConnection = FakeInboundConnection(socket, authenticatedMetadata);
    when(() => connection.close()).thenAnswer((_) async {});
    when(() => connection.isInValid()).thenReturn(false);

    final mockManager = MockInboundConnectionManager();
    final mockPool = MockInboundConnectionPool();
    when(() => mockManager.pool).thenReturn(mockPool);
    when(() => mockPool.remove(fakeConnection)).thenReturn(null);
    AtSecondaryServerImpl.getInstance().inboundConnectionManager = mockManager;
    AtSecondaryServerImpl.getInstance().currentAtSign = '@alice'.toAtsign();
  });

  // testing InboundConnectionValidator.validate(), mainly focusing on what it throws and when
  // happy path of this group is covered by inbound message listener.
  group('A test to verify commands are properly invalidated in the buffer', () {
    test('validate a successful command -> should pass', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('lookup:public:publickey@alice\n').toList(),
            connection),
        returnsNormally,
      );
    });

    test('validate a failed verb (not a verb name)', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('lookupdjflsdfspublickeylice:').toList(), connection),
        throwsA(isA<InvalidSyntaxException>()),
      );
    });

    test('validate a failed verb (trying to run authenticated verb)', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('monitor\n').toList(), connection),
        throwsA(isA<UnAuthenticatedException>()),
      );
    });

    test('validate all unauthenticated top-level verbs -> should pass', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      _expectCommandsToValidate(unauthenticatedTopLevelCommands, connection);
    });

    test('validate all authenticated top-level verbs unauthenticated -> fail',
        () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      _expectCommandsToRequireAuth(authenticatedTopLevelCommands, connection);
    });

    test('validate all authenticated top-level verbs authenticated -> pass',
        () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      _expectCommandsToValidate(authenticatedTopLevelCommands, connection);
    });

    test('validate subcommand auth requirements for notify/keys/enroll', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      _expectCommandsToValidate(subcommandsAllowedWithoutAuth, connection);
      _expectCommandsToRequireAuth(subcommandsRequiringAuth, connection);
    });

    test('validate scan with trailing arguments bypasses verb parsing', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
          utf8.encode('scan this-is-accepted\n').toList(),
          connection,
        ),
        returnsNormally,
      );
    });

    test('validate monitor with trailing arguments bypasses verb parsing', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
          utf8.encode('monitor this-is-accepted\n').toList(),
          connection,
        ),
        returnsNormally,
      );
    });

    test('invalidate bad connection', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      when(() => connection.isInValid()).thenReturn(true);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('monitor\n').toList(), connection),
        throwsA(isA<ConnectionInvalidException>()),
      );
    });

    test('invalidate (non authenticated junk)', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      when(() => connection.isInValid()).thenReturn(true);
      expect(
        () => InboundCommandValidator.validate(
            utf8
                .encode(
                    'monitoradshfajdsfkjalsdkjflaksdjlfkajsdlkfjalksdjflaksdjflaksdjflkadsjflkasdjflkajsdlkfjasldkfjalksdjflaksdjflaksdjfalskdfjalsdkfjalksdjfalksdjflaksdjflaksdjflaksdjflakdsjflakdsjfalksdjflaksdjflaksdjflaksdjflaksdjflaksdjflaksdjflaksdjflaksdjflaksdjflaksdjfalskdjfalskdjfalksdjfalskdjfalksdjflaskdjfalksdjfalskdjfalsdkfjalsdkjf')
                .toList(),
            connection),
        throwsA(isA<ConnectionInvalidException>()),
      );
    });

    test('rawVerb longer than 64 chars throws InvalidSyntaxException', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('${'a' * 65}:rest\n').toList(), connection),
        throwsA(isA<InvalidSyntaxException>()
            .having((e) => e.message, 'message', contains('invalid length'))),
        reason: 'refused by the length check, not by the verb lookup',
      );
    });

    test('rawVerb of exactly 64 chars falls through to tryParse-null', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('${'a' * 64}:rest\n').toList(), connection),
        throwsA(isA<InvalidSyntaxException>().having((e) => e.message,
            'message', contains('does not match protocol spec'))),
        reason: '64 is within the length check, so the verb lookup refuses it',
      );
    });

    test('pol-authenticated connection passes auth-required top-level verbs',
        () {
      final pol = InboundConnectionMetadata()..isPolAuthenticated = true;
      when(() => connection.metaData).thenReturn(pol);
      _expectCommandsToValidate(authenticatedTopLevelCommands, connection);
    });
    test('pol-authenticated connection passes auth-required subcommands', () {
      final pol = InboundConnectionMetadata()..isPolAuthenticated = true;
      when(() => connection.metaData).thenReturn(pol);
      _expectCommandsToValidate(subcommandsRequiringAuth, connection);
    });

    test('unknown enroll subcommand needs a login', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('enroll:foobar:rest\n').toList(), connection),
        throwsA(isA<UnAuthenticatedException>()),
      );
    });

    test('enroll without colon needs a login', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('enroll\n').toList(), connection),
        throwsA(isA<UnAuthenticatedException>()),
      );
    });

    test('notify without colon throws UnAuth (fallback to verb.requiresAuth)',
        () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('notify\n').toList(), connection),
        throwsA(isA<UnAuthenticatedException>()),
      );
    });

    test('empty bytes throws InvalidSyntaxException', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate([], connection),
        throwsA(isA<InvalidSyntaxException>()),
      );
    });

    test('whitespace-only input throws InvalidSyntaxException', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('   \n').toList(), connection),
        throwsA(isA<InvalidSyntaxException>()),
      );
    });

    test('leading whitespace is stripped before parsing', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('   lookup:public:publickey@alice\n').toList(),
            connection),
        returnsNormally,
      );
    });

    test('leading colon produces empty rawVerb and throws', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode(':something\n').toList(), connection),
        throwsA(isA<InvalidSyntaxException>()),
      );
    });

    test('valid verb with >256 trailing bytes still validates from prefix', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      final big = 'update:public:phone@alice ${'x' * 400}\n';
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode(big).toList(), connection),
        returnsNormally,
      );
    });

    test('>256 bytes of unrecognised junk throws based on the prefix', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('${'z' * 400}\n').toList(), connection),
        throwsA(isA<InvalidSyntaxException>()),
      );
    });

    test('malformed UTF-8 bytes do not leak FormatException', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            [0xFF, 0xFE, 0xFD, ...utf8.encode(':rest\n')], connection),
        throwsA(isA<InvalidSyntaxException>()),
      );
    });

    test('subcommandsRequiringAuth pass when authenticated', () {
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      _expectCommandsToValidate(subcommandsRequiringAuth, connection);
    });

    test(
        '`scan `/`monitor ` substring inside a value does NOT bypass auth check',
        () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('update:public:phone@alice scan some-text\n').toList(),
            connection),
        throwsA(isA<UnAuthenticatedException>()),
      );
      expect(
        () => InboundCommandValidator.validate(
            utf8.encode('update:public:phone@alice monitor stuff\n').toList(),
            connection),
        throwsA(isA<UnAuthenticatedException>()),
      );
    });

    test('an HTTP request is refused as one', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      for (final request in [
        'GET /publickey HTTP/1.1',
        'HEAD / HTTP/1.1',
        'POST /x HTTP/1.1',
        'DELETE /x HTTP/1.1',
        'GET /public:phone.wavi@alice HTTP/1.1',
        'GET /${'a/' * 40}index.html HTTP/1.1',
        'PRI * HTTP/2.0',
      ]) {
        expect(
            () => InboundCommandValidator.validate(
                utf8.encode('$request\r\n'), connection),
            throwsA(isA<HttpRequestWithoutAlpnException>()),
            reason: request);
      }
    });

    test('control: what is not an HTTP request is not refused as one', () {
      when(() => connection.metaData).thenReturn(unAuthenticatedMetadata);
      for (final command in [
        'get / HTTP/1.1',
        'GETTER /x HTTP/1.1',
        'DELETE:phone@alice',
        'bogus',
      ]) {
        expect(
            () => InboundCommandValidator.validate(
                utf8.encode('$command\n'), connection),
            throwsA(isNot(isA<HttpRequestWithoutAlpnException>())),
            reason: command);
      }
    });
  });

  group(
      'A test to verify that the message listener is properly handling commands in the buffer',
      () {
    test('validate one-word commands -> should pass', () async {
      var listener = InboundMessageListener(fakeConnection);
      final streamFuture = expectLater(
          sc.stream,
          emitsInOrder([
            equalsIgnoringCase('scan'),
            equalsIgnoringCase('info'),
          ]));
      listener.listen(callback);
      fakeConnection.socket.addData('scan\n');
      fakeConnection.socket.addData('info\n');
      await streamFuture;
    });

    test('validate a colon separated command -> should pass', () async {
      var listener = InboundMessageListener(fakeConnection);
      var lookup = 'lookup:public:publickey@alice:metadata:ttl:0\n';
      var from = 'from:@mchicken\n';
      var pkam = 'pkam:superadvancedcoolsignature\n';
      final streamFuture = expectLater(
          sc.stream,
          emitsInOrder([
            equalsIgnoringCase(lookup.trim()),
            equalsIgnoringCase(from.trim()),
            equalsIgnoringCase(pkam.trim()),
          ]));
      listener.listen(callback);
      fakeConnection.socket.addData(lookup);
      fakeConnection.socket.addData(from);
      fakeConnection.socket.addData(pkam);
      await streamFuture;
    });

    test('validate a colon & json included command -> should pass', () async {
      var listener = InboundMessageListener(fakeConnection);
      listener.listen(callback);
      var enroll =
          'enroll:request:{"appName":"wavi","deviceName":"iphone","namespaces":{"wavi":"rw"},"otp":"<otp>","apkamPublicKey":"<apkamPublicKey>","encryptedAPKAMSymmetricKey": "<encryptedAPKAMSymmetricKey>"}\n';
      final streamFuture = expectLater(
          sc.stream,
          emitsInOrder([
            equalsIgnoringCase(enroll.trim()),
          ]));
      fakeConnection.socket.addData(enroll);
      await streamFuture;
    });

    test('partial command validation -> should pass', () async {
      // receive command in increments, expect to validate by packet2
      // shouldn't fail and should emit one command.
      when(() => connection.metaData).thenReturn(authenticatedMetadata);
      var listener = InboundMessageListener(fakeConnection);
      listener.listen(callback);
      var enroll =
          'enroll:request:{"appName":"wavi","deviceName":"iphone","namespaces":{"wavi":"rw"},"otp":"<otp>","apkamPublicKey":"<apkamPublicKey>","encryptedAPKAMSymmetricKey": "<encryptedAPKAMSymmetricKey>"}\n';
      final packet1 = enroll.substring(0, 5);
      final packet2 = enroll.substring(5, 40);
      final packet3 = enroll.substring(40);
      final streamFuture = expectLater(
          sc.stream,
          emitsInOrder([
            equalsIgnoringCase(enroll.trim()),
          ]));
      fakeConnection.socket.addData(packet1);
      fakeConnection.socket.addData(packet2);
      fakeConnection.socket.addData(packet3);
      await streamFuture;
    });

    test('validate representative command for each verb -> should pass',
        () async {
      var listener = InboundMessageListener(fakeConnection);
      listener.listen(callback);
      final streamFuture = expectLater(
          sc.stream,
          emitsInOrder(representativeListenerCommands
              .map((command) => equalsIgnoringCase(command.trim()))
              .toList()));
      for (final command in representativeListenerCommands) {
        fakeConnection.socket.addData(command);
      }
      await streamFuture;
    });

    test(
        'lookup arriving in two TCP flows ("loo" + "kup:publickey@alice\\n") '
        'reassembles into one command emission and no error frames', () async {
      // Reproducer for a production bug. When a command's bytes arrive
      // in two TCP flows AND the first flow's bytes are shorter than
      // the verb name, InboundCommandValidator.validate runs against
      // the partial prefix on the first flow, fails (AtVerb.tryParse
      // returns null for 'loo'), the buffer is cleared, and the
      // second flow is then validated alone (also rejected). The
      // client sees two `error:…\n@` frames written to its connection
      // instead of the single successful response it should get.
      //
      // The expected behaviour: the listener should reassemble the
      // two flows into one command, emit it once via the callback,
      // and write nothing to the connection in this layer.
      var listener = InboundMessageListener(fakeConnection);
      final emissions = <String>[];
      final sub = sc.stream.listen(emissions.add);
      listener.listen(callback);

      // GlobalExceptionHandler's _getPrompt reads
      // AtSecondaryServerImpl.getInstance().currentAtSign — set it
      // so that the error-handling path can actually write to the
      // connection (otherwise it throws an unrelated `late field`
      // error, the catch-on-Exception in the buffer listener doesn't
      // catch the Error, and `_buffer.clear()` never runs — masking
      // the bug as a successful reassembly).
      AtSecondaryServerImpl.getInstance().currentAtSign = '@alice'.toAtsign();

      const cmd = 'lookup:publickey@alice\n';
      fakeConnection.socket.addData(cmd.substring(0, 3)); // 'loo'
      // Yield to the event loop so the message + buffer listeners
      // process the first flow BEFORE the second arrives — mirroring
      // a real TCP flow gap. Without this, both flows land in the
      // buffer before any listener fires and the validator sees the
      // already-reassembled command, hiding the bug.
      await Future.delayed(Duration(milliseconds: 10));
      fakeConnection.socket
          .addData(cmd.substring(3)); //    'kup:publickey@alice\n'

      // Drain microtasks + give the listener a moment to process.
      await Future.delayed(Duration(milliseconds: 50));
      await sub.cancel();

      // Pin both the emission count and the contents (per the
      // count-emissions-not-just-the-last rule).
      expect(emissions, [cmd.trim()],
          reason: 'Expected one command emission with the reassembled '
              'lookup. With the current validate-on-first-flow logic, '
              'the prefix "loo" fails validation, the buffer is '
              'cleared, and zero commands are emitted.');

      // The listener layer shouldn't write to the connection on the
      // success path. Any writes here indicate a `GlobalExceptionHandler`
      // `error:…\n@` frame leaking out — the double-write the
      // production logs show.
      expect(fakeConnection.writes, isEmpty,
          reason: 'Expected no error frames written; the connection saw '
              '${fakeConnection.writes.length} write(s): '
              '${fakeConnection.writes}');
    });
  });

  group('A test to verify commands are framed one per terminator', () {
    /// Feeds [flows] into a listener over [fakeConnection], one addData per
    /// element with [gapMillis] between them, and returns the commands the
    /// listener dispatched.
    Future<List<String>> dispatchedFor(List<String> flows,
        {int gapMillis = 0}) async {
      final commands = <String>[];
      InboundMessageListener(fakeConnection).listen(
          (String command, InboundConnection connection) async =>
              commands.add(command));
      for (final flow in flows) {
        fakeConnection.socket.addData(flow);
        if (gapMillis > 0) {
          await Future.delayed(Duration(milliseconds: gapMillis));
        }
      }
      await Future.delayed(Duration(milliseconds: 60));
      return commands;
    }

    test('monitor then noop:0 in ONE flow are dispatched as two commands',
        () async {
      // Reproducer for a production bug. at_lookup runs `noop:0` heartbeats
      // on the same connection it runs the monitor on. When two commands
      // landed in one read event the buffer dispatched everything it held as
      // a single command -- 'monitor\nnoop:0' -- which no verb syntax
      // matches (the regexes are `^..$` without multiLine, and `.` does not
      // cross a newline). The client got one error:AT0003 frame, the monitor
      // was never registered and the noop never ran, on a connection that
      // stayed open: a client reporting `listening` while permanently deaf.
      expect(await dispatchedFor(['monitor\nnoop:0\n']), ['monitor', 'noop:0'],
          reason: 'Both commands should be dispatched, in arrival order');
      expect(fakeConnection.writes, isEmpty,
          reason: 'Neither command is a syntax error, so this layer should '
              'write nothing; the connection saw ${fakeConnection.writes}');
    });

    test('the other order is framed too (noop:0 then monitor)', () async {
      // The bare `monitor` arm above fails in InboundCommandValidator (the
      // first colon lands inside `noop:0`, so the verb reads as
      // 'monitor\nnoop'), this one gets past it and fails in the verb
      // syntax. Both orders have to be pinned: they break in different
      // places.
      expect(await dispatchedFor(['noop:0\nmonitor\n']), ['noop:0', 'monitor'],
          reason: 'Both commands should be dispatched, in arrival order');
      expect(fakeConnection.writes, isEmpty);
    });

    test('three commands in one flow are dispatched in order', () async {
      expect(
          await dispatchedFor(['from:@alice\nscan\ninfo\n']),
          ['from:@alice', 'scan', 'info'],
          reason: 'The drain loop should not stop after the first command');
    });

    test('a fragmented command followed by a pipelined one', () async {
      // The fragment reassembly and the framing have to hold at once: the
      // first flow ends mid-command and the second carries its tail AND a
      // whole further command.
      expect(
          await dispatchedFor(['lookup:publi', 'ckey@alice\nnoop:0\n'],
              gapMillis: 15),
          ['lookup:publickey@alice', 'noop:0'],
          reason: 'The tail of flow 1 and the head of flow 2 are one command; '
              'what follows the terminator is a second one');
      expect(fakeConnection.writes, isEmpty);
    });

    test('a partial command left after the terminator stays buffered',
        () async {
      // Flow 1 holds one complete command plus the first bytes of the next.
      // The complete one goes out now; the partial must survive in the
      // buffer until flow 2 completes it, rather than being dispatched
      // truncated or binned.
      expect(await dispatchedFor(['from:@alice\nnoo', 'p:0\n'], gapMillis: 15),
          ['from:@alice', 'noop:0'],
          reason: 'The trailing partial command must be preserved across '
              'flows');
      expect(fakeConnection.writes, isEmpty);
    });

    test('a pipelined command waits for the previous handler to finish',
        () async {
      // Pipelined commands are dispatched one at a time: a request-response
      // protocol whose replies come back in completion order rather than
      // arrival order would hand the client the wrong reply for its command.
      final events = <String>[];
      InboundMessageListener(fakeConnection).listen(
          (String command, InboundConnection connection) async {
            events.add('start:$command');
            await Future.delayed(Duration(milliseconds: 20));
            events.add('end:$command');
          });
      fakeConnection.socket.addData('scan\ninfo\n');
      await Future.delayed(Duration(milliseconds: 150));
      expect(events, ['start:scan', 'end:scan', 'start:info', 'end:info'],
          reason: 'info must not start until scan has finished');
    });

    test('a rejected command bins the rest of the pipeline', () async {
      // `update` requires auth and `from:`/`scan` do not. The refusal has to
      // stop the drain: dispatching the commands queued behind a rejected
      // one would run them for a caller the validator has just refused.
      AtSecondaryServerImpl.getInstance().currentAtSign = '@alice'.toAtsign();
      final unauthenticated =
          FakeInboundConnection(FakeSocket(), InboundConnectionMetadata());
      final commands = <String>[];
      InboundMessageListener(unauthenticated).listen(
          (String command, InboundConnection connection) async =>
              commands.add(command));
      unauthenticated.socket
          .addData('from:@alice\nupdate:public:phone@alice 1234\nscan\n');
      await Future.delayed(Duration(milliseconds: 60));
      expect(commands, ['from:@alice'],
          reason: 'update is refused unauthenticated, and scan is queued '
              'behind it');
      expect(unauthenticated.writes.length, 1,
          reason: 'One error frame, for the refused update: '
              '${unauthenticated.writes}');
      expect(unauthenticated.writes.single, startsWith('error:'));
    });

    test('a command arriving DURING another command\'s handler is dispatched '
        'after it, not alongside it', () async {
      // The append signal for flow 2 lands while the drain loop is awaiting
      // flow 1's handler, and is dropped. The running loop has to pick those
      // bytes up when it comes back round, because nothing else will signal
      // it: a dropped signal with no follow-up flow would leave the command
      // sitting in the buffer for ever.
      final events = <String>[];
      InboundMessageListener(fakeConnection).listen(
          (String command, InboundConnection connection) async {
            events.add('start:$command');
            await Future.delayed(Duration(milliseconds: 40));
            events.add('end:$command');
          });
      fakeConnection.socket.addData('scan\n');
      await Future.delayed(Duration(milliseconds: 10));
      fakeConnection.socket.addData('info\n');
      await Future.delayed(Duration(milliseconds: 200));
      expect(events, ['start:scan', 'end:scan', 'start:info', 'end:info'],
          reason: 'info must be dispatched, and only once scan has finished');
    });

    test('an empty flow does not disturb the buffer', () async {
      // A WebSocket client can deliver an empty message, which reaches the
      // buffer as a zero-byte append. Asking an empty buffer for its last
      // byte raises a StateError, which is an Error rather than an Exception
      // — so it is not caught where a bad command is, and the connection is
      // torn down for a message that said nothing.
      expect(await dispatchedFor(['', 'scan\n'], gapMillis: 15), ['scan'],
          reason: 'The empty flow should be inert, and the command after it '
              'should still be dispatched');
      expect(fakeConnection.closeCount, 0,
          reason: 'An empty flow must not close the connection');
      expect(fakeConnection.writes, isEmpty);
    });

    test('@exit mid-pipeline stops the drain', () async {
      expect(await dispatchedFor(['scan\n@exit\nfrom:@alice\n']), ['scan'],
          reason: '@exit closes the connection; anything queued behind it '
              'must not be dispatched');
      expect(fakeConnection.closeCount, 1,
          reason: '@exit closes the connection');
      expect(fakeConnection.writes, isEmpty,
          reason: 'nothing is written in reply to @exit, but the connection '
              'saw ${fakeConnection.writes}');
    });

    test('a complete command is copied out of the buffer once', () {
      final buffer = _CopyCountingBuffer()
        ..append(utf8.encode('from:@alice\nnoop:0\n'));
      expect(utf8.decode(buffer.takeCommand(fakeConnection)!), 'from:@alice');
      expect(utf8.decode(buffer.takeCommand(fakeConnection)!), 'noop:0');
      expect(buffer.takeCommand(fakeConnection), isNull);
      expect(buffer.copies, 2,
          reason: 'getData() copies the whole buffer, so validating a '
              'command must reuse the copy it is taken from');
    });

    test(
        'a command still arriving is validated once it is long enough to '
        'judge', () {
      final unauthenticated =
          FakeInboundConnection(socket, unAuthenticatedMetadata);
      final buffer = StreamableByteBuffer()
        ..append(utf8.encode('update:public:k'));
      expect(buffer.takeCommand(unauthenticated), isNull,
          reason: '15 bytes is below minBytesForValidation, so judging them '
              'could reject the first fragment of a legitimate command');
      buffer.append(utf8.encode('@'));
      expect(() => buffer.takeCommand(unauthenticated),
          throwsA(isA<UnAuthenticatedException>()),
          reason: 'At 16 bytes the verb is known, so an unauthenticated '
              'update is refused before its terminator arrives');
    });

    test('a rejected command is left in the buffer', () {
      final buffer = StreamableByteBuffer()
        ..append(utf8.encode('update:public:k@alice v\nnoop:0\n'));
      final before = buffer.getData();
      expect(
          () => buffer.takeCommand(
              FakeInboundConnection(socket, unAuthenticatedMetadata)),
          throwsA(isA<UnAuthenticatedException>()));
      expect(buffer.getData(), before,
          reason: 'takeCommand throws before it changes the buffer, so the '
              'caller decides what happens to what it holds');
    });
  });

  group('An HTTP request on an atProtocol connection', () {
    late FakeInboundConnection client;
    setUp(() {
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      client = FakeInboundConnection(FakeSocket(), InboundConnectionMetadata());
    });

    /// Sends [data], [pieceLength] bytes at a time when given, waits for the
    /// reply, then long enough for a close that follows it to land.
    Future<void> send(String data, {int? pieceLength}) async {
      InboundMessageListener(client).listen(callback);
      final int step = pieceLength ?? data.length;
      for (int i = 0; i < data.length; i += step) {
        client.socket.addData(
            data.substring(i, i + step < data.length ? i + step : data.length));
      }
      final giveUp = DateTime.now().add(const Duration(seconds: 1));
      while (client.writes.isEmpty && DateTime.now().isBefore(giveUp)) {
        await Future.delayed(const Duration(milliseconds: 10));
      }
      await Future.delayed(const Duration(milliseconds: 50));
    }

    test('is answered with the ALPN requirement, then closed', () async {
      await send('GET /publickey HTTP/1.1\r\nHost: alice\r\n\r\n');
      expect(client.writes, [
        'error:AT0003-Exception: HTTP requests must negotiate ALPN http/1.1\n@'
      ]);
      expect(client.closeCount, 1,
          reason: 'an HTTP client waits for a response it will never get '
              'until the connection closes');
    });

    test('arriving a few bytes at a time is refused before its line ends',
        () async {
      await send('GET /publickey HTTP/1.1', pieceLength: 3);
      expect(client.writes, [
        'error:AT0003-Exception: HTTP requests must negotiate ALPN http/1.1\n@'
      ]);
      expect(client.closeCount, 1);
    });

    test('control: an invalid verb is answered as one, then closed', () async {
      await send('bogus\n');
      expect(client.writes, [
        'error:AT0003-Exception: Received invalid verb that does not match '
            'protocol spec\n@'
      ]);
      expect(client.closeCount, 1);
    });
  });

  group('Bad syntax on a connection', () {
    setUp(() {
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
    });

    /// Feeds [data] to a listener over [client] and waits for the reply.
    Future<void> send(FakeInboundConnection client, String data) async {
      InboundMessageListener(client).listen(callback);
      client.socket.addData(data);
      await Future.delayed(const Duration(milliseconds: 60));
    }

    test('unauthenticated, is answered once and the connection closed',
        () async {
      // NOTE the validator throws on the first command, so the drain bins the
      // rest of what arrived with it: one answer, however many lines follow.
      final client =
          FakeInboundConnection(FakeSocket(), InboundConnectionMetadata());
      await send(client, 'zz:a\nzz:b\nzz:c\n');
      expect(client.writes, hasLength(1), reason: '${client.writes}');
      expect(client.writes.single, startsWith('error:AT0003'));
      expect(client.closeCount, 1);
    });

    test('authenticated, is answered and the connection left open', () async {
      final client = FakeInboundConnection(
          FakeSocket(), InboundConnectionMetadata()..isAuthenticated = true);
      await send(client, 'zz:a\n');
      expect(client.writes.single, startsWith('error:AT0003'));
      expect(client.closeCount, 0,
          reason: 'a typo does not cost the client its session');
    });

    test('from a verb handler, unauthenticated, closes the connection',
        () async {
      // A handler whose syntax does not match throws the same exception the
      // validator does, and is treated the same way.
      final client =
          FakeInboundConnection(FakeSocket(), InboundConnectionMetadata());
      await GlobalExceptionHandler.getInstance().handle(
          InvalidSyntaxException('Syntax Exception'),
          atConnection: client);
      expect(client.writes.single, startsWith('error:AT0003'));
      expect(client.closeCount, 1);
    });

    test('from a verb handler, pol-authenticated, leaves the connection open',
        () async {
      final client = FakeInboundConnection(
          FakeSocket(), InboundConnectionMetadata()..isPolAuthenticated = true);
      await GlobalExceptionHandler.getInstance().handle(
          InvalidSyntaxException('Syntax Exception'),
          atConnection: client);
      expect(client.writes.single, startsWith('error:AT0003'));
      expect(client.closeCount, 0);
    });

    test('control: an invalid atKey, unauthenticated, leaves it open',
        () async {
      final client =
          FakeInboundConnection(FakeSocket(), InboundConnectionMetadata());
      await GlobalExceptionHandler.getInstance()
          .handle(InvalidAtKeyException('bad key'), atConnection: client);
      expect(client.writes, hasLength(1));
      expect(client.closeCount, 0);
    });
  });

  group('GlobalExceptionHandler', () {
    test('logs an exception message with its control characters escaped',
        () async {
      // Several handlers include request text in the message.
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      final AtSignLogger handlerLogger = logger;
      final Level prior = handlerLogger.logger.level;
      handlerLogger.level = 'finest';
      final records = <LogRecord>[];
      final sub = handlerLogger.logger.onRecord.listen(records.add);
      try {
        await GlobalExceptionHandler.getInstance().handle(
            InvalidAtKeyException('k\r\x1b[2J\nyy'),
            atConnection: FakeInboundConnection(FakeSocket(),
                InboundConnectionMetadata()..isAuthenticated = true));
      } finally {
        await sub.cancel();
        handlerLogger.logger.level = prior;
      }
      expect(records.single.message, contains(r'k\r\x1b[2J\nyy'));
      expect(records.single.message,
          isNot(matches(RegExp(r'[\x00-\x1f\x7f-\x9f]'))));
    });

    for (final (String who, bool isAuthenticated) in [
      ('has not authenticated', false),
      ('has authenticated', true),
    ]) {
      test(
          'logs a command over its limit at INFO, naming the connection, when the connection $who',
          () async {
        final InboundConnectionMetadata metadata = InboundConnectionMetadata()
          ..sessionID = '_session'
          ..isAuthenticated = isAuthenticated;
        final Level prior = logger.logger.level;
        logger.level = 'finest';
        final List<LogRecord> records = <LogRecord>[];
        final StreamSubscription<LogRecord> sub =
            logger.logger.onRecord.listen(records.add);
        try {
          await GlobalExceptionHandler.getInstance().handle(
              BufferOverFlowException('over the limit'),
              atConnection: FakeInboundConnection(FakeSocket(), metadata));
        } finally {
          await sub.cancel();
          logger.logger.level = prior;
        }

        expect(records.single.level, Level.INFO);
        expect(records.single.message,
            '${'_session'.hashCode}|Exception: over the limit');
      });
    }
  });

  group('The most bytes a command may take', () {
    test('after login, more than 10240000 is answered AT0005, then closed',
        () async {
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      final client = _ClosableConnection(
          InboundConnectionMetadata()..isAuthenticated = true);
      InboundMessageListener(client).listen(callback);

      client.socket.addData('a' * 10240001);
      await client.closed;

      expect(
          client.writes.single,
          'error:AT0005-Buffer limit exceeded :'
          ' A command is at most 10240000 bytes\n@alice@');
      expect(client.closeCount, 1);
    });
  });

  group('Given a connection that has not authenticated', () {
    test(
        'when a login and a command over the limit arrive in one read, then neither is taken and it is refused',
        () async {
      final client = _ClosableConnection(InboundConnectionMetadata());
      final List<String> taken = <String>[];
      InboundMessageListener(client)
          .listen((String command, InboundConnection _) async {
        taken.add(command);
      });

      client.socket
          .addData('pkam:signature\nupdate:phone.wavi@alice ${'v' * 65537}\n');
      await client.closed;
      await pumpEventQueue();

      expect(taken, isEmpty);
      expect(client.writes.single, startsWith('error:AT0005'));
      expect(client.closeCount, 1);
    });

    test(
        'when a command arrives while the refusal of a longer one is being written, then it is not taken',
        () async {
      final client = _BlockedConnection();
      final List<String> taken = <String>[];
      InboundMessageListener(client)
          .listen((String command, InboundConnection _) async {
        taken.add(command);
      });
      client.socket.addData('pkam:${'a' * 65532}');
      await pumpEventQueue();
      expect(client.writes.single, startsWith('error:AT0005'),
          reason: 'precondition: refused');
      expect(client.closeCount, 0,
          reason: 'precondition: the refusal is still being written');

      client.socket.addData('info:brief\n');
      await pumpEventQueue();

      expect(taken, isEmpty);
      expect(client.writes, hasLength(1));
    });
  });

  group('Given a WebSocket message over the limit that has not ended', () {
    test('when more of it arrives, then it is refused once and none is admitted',
        () async {
      final client =
          FakeInboundConnection(FakeSocket(), InboundConnectionMetadata());
      final listener = InboundMessageListener(client);

      expect(listener.admits(65536), isTrue);
      expect(listener.admits(1), isFalse);
      expect(listener.admits(1), isFalse);
      await pumpEventQueue();

      expect(client.writes.single, startsWith('error:AT0005'));
      expect(client.closeCount, 1);
    });

    test(
        'when the refusal cannot be written, then the connection is closed and no error is left unhandled',
        () async {
      final List<Object> unhandled = <Object>[];
      final client = _UnwritableConnection();

      runZonedGuarded(() => InboundMessageListener(client).admits(65537),
          (Object e, _) => unhandled.add(e));
      await client.closed;
      await pumpEventQueue();

      expect(unhandled, isEmpty);
    });
  });

  group('An invalid verb', () {
    test('is logged at finer, with its control characters escaped', () {
      final AtSignLogger logger = InboundCommandValidator.logger;
      final Level prior = logger.logger.level;
      logger.level = 'finest';
      final records = <LogRecord>[];
      final sub = logger.logger.onRecord.listen(records.add);
      try {
        expect(
            () => InboundCommandValidator.validate(
                utf8.encode('zz:\x1b[2J\ryy'),
                FakeInboundConnection(
                    FakeSocket(), InboundConnectionMetadata())),
            throwsA(isA<InvalidSyntaxException>()));
      } finally {
        unawaited(sub.cancel());
        logger.logger.level = prior;
      }
      expect(records.map((r) => r.level), [Level.FINER],
          reason: 'an unrecognised verb is routine; it is not for an operator');
      expect(records.single.message, contains(r'zz:\x1b[2J\ryy'));
      expect(records.single.message, isNot(contains('\r')));
      expect(records.single.message, isNot(contains('\x1b')));
    });
  });
}
