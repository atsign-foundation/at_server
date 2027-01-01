import 'dart:async';
import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart'
    as exceptions;
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:at_secondary/src/verb/handler/response/base_response_handler.dart';
import 'package:at_secondary/src/verb/handler/response/default_response_handler.dart';
import 'package:at_secondary/src/verb/handler/response/from_response_handler.dart';
import 'package:at_secondary/src/verb/handler/response/monitor_response_handler.dart';
import 'package:at_secondary/src/verb/handler/response/pol_response_handler.dart';
import 'package:at_secondary/src/verb/handler/response/stats_response_handler.dart';
import 'package:at_secondary/src/verb/manager/response_handler_manager.dart';
import 'package:at_secondary/src/verb/manager/verb_handler_manager.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';
import 'package:at_utils/at_logger.dart';
import 'package:logging/logging.dart' show Level, LogRecord;
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'enrollment_test_utils.dart';
import 'test_utils.dart';

const String _lineFeed = 'first line\nsecond line';
const String _carriageReturn = 'first line\rsecond line';

/// What @alice's client is answered with when the answer to [verb] is not one
/// line.
String _notOneLine(String verb) => 'error:AT0011-Internal server exception :'
    ' the answer to $verb is not one line\n@alice@';

/// Catalogue: features/connection/answer_is_one_line.feature
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('${backend.name}:', () {
      late Connection client;

      setUp(() async {
        await setUpAtSignBound(backend: backend);
        verbs = DefaultVerbHandlerManager(
          keyValueStore,
          mockOutboundClientManager,
          cacheManager,
          statsNotificationService,
          notificationManager,
          enMgr,
          alice,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: atDirectory,
        );
        client = aliceClient();
      });

      tearDown(() async => await verbTestsTearDown());

      /// What the atServer answers [command] with on [on], or on @alice's
      /// client's connection.
      Future<String> answer(String command, {Connection? on}) async {
        final Connection connection = on ?? client;
        connection.writes.clear();
        await send(command, connection);
        return connection.writes.single;
      }

      /// Has @bob's atServer answer [request] with [line].
      void bobAnswers(String request, String line) =>
          when(() => mockOutboundConnection.write('$request\n')).thenAnswer(
              (_) async => socketOnDataFn(utf8.encode('$line\n$alice@')));

      /// Has @bob's atServer answer a lookup of phone.wavi@bob with a record
      /// holding [value] and [ttr].
      Future<void> bobHolds(String value, {int? ttr}) async {
        final String record = SecondaryUtil.prepareResponseData(
            'all',
            createRandomAtData(bob,
                data: value, commonsMetadata: Metadata()..ttr = ttr),
            key: '$alice:phone.wavi$bob')!;
        bobAnswers('lookup:phone.wavi@bob', 'data:$value');
        bobAnswers('lookup:all:phone.wavi@bob', 'data:$record');
      }

      Future<void> store(String key, String value, {int? ttr}) =>
          keyValueStore.put(
              key,
              AtData()
                ..data = value
                ..metaData = (AtMetaData()..ttr = ttr));

      Future<void> cache(String value) =>
          store('cached:$alice:phone.wavi$bob', value, ttr: -1);
      Future<void> own(String value) => store('phone.wavi$alice', value);
      Future<void> ownPublic(String value) =>
          store('public:phone.wavi$alice', value);

      for (final (
            String record,
            Future<void> Function(String) hold,
            String command,
            String verb
          ) in [
        ('from @bob', bobHolds, 'lookup:phone.wavi@bob', 'lookup'),
        ('from @bob', bobHolds, 'plookup:phone.wavi@bob', 'plookup'),
        ('cached', cache, 'lookup:phone.wavi@bob', 'lookup'),
        ('cached', cache, 'llookup:cached:@alice:phone.wavi@bob', 'llookup'),
        ("@alice's own", own, 'llookup:phone.wavi@alice', 'llookup'),
      ]) {
        for (final (String lineEnd, String value) in [
          ('line feed', _lineFeed),
          ('carriage return', _carriageReturn),
        ]) {
          test(
              'A value that is not one line is refused in the plain form: '
              '$record, $lineEnd, $command', () async {
            await hold(value);

            expect(await answer(command), _notOneLine(verb));

            expect(client.closeCount, 0);
            expect(await answer('noop:0'), 'data:ok\n@alice@');
          });
        }
      }

      test(
          'A value that is not one line is refused in the plain form: '
          'a client that has not logged in', () async {
        await ownPublic(_lineFeed);
        final Connection stranger = unauthenticated();

        expect(await answer('lookup:phone.wavi@alice', on: stranger),
            'error:AT0011-Exception: the answer to lookup is not one line\n@');

        expect(stranger.closeCount, 0);
        await ownPublic('one line');
        expect(await answer('lookup:phone.wavi@alice', on: stranger),
            'data:one line\n@');
      });

      test(
          'A value that is not one line is refused in the plain form: '
          'a client that reads errors as JSON', () async {
        await own(_lineFeed);
        client.metadata.clientVersion = '3.0.38';

        expect(
            await answer('llookup:phone.wavi@alice'),
            'error:{"errorCode":"AT0011","errorDescription":'
            '"Internal server exception :'
            ' the answer to llookup is not one line"}\n@alice@');
      });

      for (final (
            String record,
            Future<void> Function(String) hold,
            String command
          ) in [
        ('from @bob', bobHolds, 'lookup:all:phone.wavi@bob'),
        ('from @bob', bobHolds, 'plookup:all:phone.wavi@bob'),
        ('cached', cache, 'llookup:all:cached:@alice:phone.wavi@bob'),
        ("@alice's own", own, 'llookup:all:phone.wavi@alice'),
      ]) {
        test(
            'A value that is not one line is answered whole as JSON: '
            '$record, $command', () async {
          for (final String value in [_lineFeed, _carriageReturn]) {
            await hold(value);

            final String answered = await answer(command);

            expect(const LineSplitter().convert(answered), hasLength(2));
            expect(answered, endsWith('\n@alice@'));
            expect(decodeResponse(answered)['data'], value);
          }
        });
      }

      test('A value that is not one line is answered whole as JSON: batch:',
          () async {
        await own(_lineFeed);

        final String answered = await answer(
            'batch:[{"id":1,"command":"llookup:phone.wavi@alice"}]');

        expect(const LineSplitter().convert(answered), hasLength(2));
        final List<dynamic> entries =
            jsonDecode(answered.split('\n').first.substring('data:'.length));
        expect(entries.single['response']['data'], _lineFeed);
      });

      for (final (String name, String value, String answered) in [
        ('one line', 'one line', 'data:one line'),
        ('empty', '', 'data:'),
        (
          'U+2028',
          'first part\u2028second part',
          'data:first part\u2028second part'
        ),
      ]) {
        test('A value of one line is answered as it is stored: $name',
            () async {
          await own(value);

          expect(
              await answer('llookup:phone.wavi@alice'), '$answered\n@alice@');
        });
      }

      test(
          'A cached copy that is not one line is read whole by the all: form '
          'and refused by the plain form', () async {
        const String plain = 'lookup:phone.wavi@bob';
        const String refetch = 'lookup:bypassCache:true:phone.wavi@bob';
        const String local = 'llookup:cached:@alice:phone.wavi@bob';
        const String copy = 'cached:@alice:phone.wavi@bob';
        int asked() => verify(() =>
                mockOutboundConnection.write('lookup:all:phone.wavi@bob\n'))
            .callCount;

        /// Caches @bob's record while it is two lines, which @bob then
        /// makes one.
        Future<void> cacheTwoLines() async {
          await bobHolds(_lineFeed, ttr: -1);
          expect(await answer(refetch), _notOneLine('lookup'));
          await bobHolds('one line', ttr: -1);
          expect(asked(), 1);
        }

        await cacheTwoLines();

        for (final String command in [plain, local, plain, local]) {
          expect(await answer(command), _notOneLine(command.split(':').first));
        }
        for (final String command in [
          'lookup:all:phone.wavi@bob',
          'llookup:all:cached:@alice:phone.wavi@bob'
        ]) {
          expect(decodeResponse(await answer(command))['data'], _lineFeed,
              reason: command);
        }
        for (final String command in [
          'lookup:meta:phone.wavi@bob',
          'llookup:meta:cached:@alice:phone.wavi@bob'
        ]) {
          expect(decodeResponse(await answer(command))['ttr'], -1,
              reason: command);
        }
        verifyNever(() =>
            mockOutboundConnection.write('lookup:all:phone.wavi@bob\n'));

        expect(await answer(refetch), 'data:one line\n@alice@');
        expect(asked(), 1);
        expect(await answer(local), 'data:one line\n@alice@');

        await cacheTwoLines();
        expect(await answer('delete:$copy'), startsWith('data:'));
        expect(await keyValueStore.exists(copy), isFalse);
        expect(await answer(plain), 'data:one line\n@alice@');
        expect(asked(), 1);
      });

      test('A scan answer that is not one line is refused', () async {
        bobAnswers('scan', 'data:["first.wavi@bob",\r"second.wavi@bob"]');

        expect(await answer('scan:@bob'), _notOneLine('scan'));
      });

      test('An error answer keeps its code and is one line', () async {
        expect(
            await answer('enroll:approve:${jsonEncode({
                  'enrollmentId': 'first\r\nsecond',
                  'encryptedDefaultEncryptionPrivateKey': 'private key',
                  'encryptedDefaultSelfEncryptionKey': 'self key',
                })}'),
            'error:AT0028:enrollment_id: first second is expired or invalid\n'
            '@alice@');
      });

      for (final (String lineEnd, String value) in [
        ('line feed', _lineFeed),
        ('carriage return', _carriageReturn),
      ]) {
        test(
            'An apskLegacy that is not one line is refused: '
            'enroll:request:, $lineEnd', () async {
          final String otp = _passcodeIn(await answer('otp:get'));
          final Connection device = _Device();
          Future<String> request(String apskLegacy) => answer(
              'enroll:request:${jsonEncode({
                    'appName': 'wavi',
                    'deviceName': 'device',
                    'namespaces': {'wavi': 'rw'},
                    'apkamPublicKey': 'public key',
                    'encryptedAPKAMSymmetricKey': 'symmetric key',
                    'apskLegacy': apskLegacy,
                    'otp': otp,
                  })}',
              on: device);
          final List<Object?> before = await footprint();

          expect(await request(value),
              'error:AT0022-Exception: apskLegacy must be one line\n@');

          expect(await footprint(), before);
          expect(device.closeCount, 0);
          expect(await request('first line'), startsWith('data:{'),
              reason: 'the OTP is still good');
        });

        test(
            'An apskLegacy that is not one line is refused: '
            'enroll:update:, $lineEnd', () async {
          final etu = ETU();
          await etu.init();
          final String id = (await etu.createEnrollments(n: 1)).$1.first;
          client.metadata
            ..authType = AuthType.apkam
            ..enrollmentId = id;
          Future<String> update(String apskLegacy) =>
              answer('enroll:update:${jsonEncode({
                    'enrollmentId': id,
                    'apskLegacy': apskLegacy,
                  })}');
          final String apskKey = 'public:_apsk.$id'
              '.${EnrollmentConstants.perEnrollmentApproved}$alice';
          final List<Object?> before = await footprint();

          expect(
              await update(value),
              'error:AT0022-Illegal arguments :'
              ' apskLegacy must be one line\n@alice@');

          expect(await footprint(), before);
          expect((await enMgr.getEnrollmentById(id)).apskLegacy, isNull);
          expect(await update('first line'), startsWith('data:{'));
          expect((await keyValueStore.get(apskKey))!.data, 'first line');
        });

        test(
            'An apskLegacy that is not one line is refused: '
            'enroll:link:, $lineEnd', () async {
          final etu = ETU();
          await etu.init();
          final String id = (await etu.createEnrollments(n: 1)).$1.first;
          client.metadata
            ..authType = AuthType.apkam
            ..enrollmentId = id;
          Future<String> link(String apskLegacy) =>
              answer('enroll:link:${jsonEncode({
                    'enrollmentId': id,
                    'links': {
                      'kid': {'link': <String, dynamic>{}, 'expect': null}
                    },
                    'apskLegacy': apskLegacy,
                  })}');
          final List<Object?> before = await footprint();

          expect(
              await link(value),
              'error:AT0022-Illegal arguments :'
              ' apskLegacy must be one line\n@alice@');

          expect(await footprint(), before);
          expect(await link('first line'), isNot(contains('one line')),
              reason: 'only the line end is refused for apskLegacy');
        });
      }

      test('A refused answer is logged once, without its text', () async {
        await own(_lineFeed);
        client.metadata
          ..sessionID = '_session'
          ..isAuthenticated = true;
        final BaseResponseHandler writer =
            DefaultResponseHandlerManager.getInstance()
                .getResponseHandler(LocalLookup()) as BaseResponseHandler;

        final List<LogRecord> records = await _logged(
            [writer.logger, exceptions.logger],
            () => answer('llookup:phone.wavi@alice'));

        expect(
            records.where((r) => r.level >= Level.WARNING).single,
            isA<LogRecord>()
                .having((r) => r.level, 'level', Level.WARNING)
                .having(
                    (r) => r.message,
                    'message',
                    '@alice: the answer to llookup on session _session (CRAM)'
                        ' is not one line (27 characters); answering AT0011'));
        for (final LogRecord record in records) {
          expect(record.message, isNot(contains('first')));
          expect(record.message, isNot(contains('second')));
        }
      });
    });
  }

  group('Given the writer of a verb\'s answer', () {
    setUp(() => AtSecondaryServerImpl.getInstance().currentAtSign = alice);

    final Map<String, (BaseResponseHandler, Verb, List<String>)> writers = {
      'most verbs': (
        DefaultResponseHandler(),
        LocalLookup(),
        [
          '',
          'value',
          'data:value',
          '{"data":"a\\nb"}',
          'a\u2028b\u2029c\u0085d'
        ]
      ),
      'from:': (
        FromResponseHandler(),
        From(),
        ['proof:session:challenge', 'data:proof:session:challenge']
      ),
      'pol': (PolResponseHandler(), Pol(), ['pol:$bob@']),
      'stats': (StatsResponseHandler(), Stats(), ['[{"id":"1"}]']),
      'monitor': (MonitorResponseHandler(), Monitor(), ['']),
    };
    final Map<String, (Connection Function(), String)> connections = {
      'a client': (aliceClient, '$alice@'),
      'a proved atServer': (() => peer(bob), '$bob@'),
      'a stranger': (unauthenticated, '@'),
    };

    for (final MapEntry(key: name, value: (writer, verb, results))
        in writers.entries) {
      test(
          'when an answer to $name is one line, then it is written as composed',
          () async {
        for (final (Connection Function() connect, String prompt)
            in connections.values) {
          for (final String result in results) {
            final Connection connection = connect();
            await writer.process(connection, Response()..data = result, verb);
            expect(
                connection.writes, [writer.getResponseMessage(result, prompt)]);
          }
        }
      });
    }

    test(
        'when an answer holds a line end anywhere before its own, '
        'then AT0011 is written in its place', () async {
      for (final String result in [
        '\nvalue',
        'value\n',
        'value\n\n',
        'val\nue',
        '\rvalue',
        'value\r',
        'val\r\nue',
        '\n\n',
      ]) {
        for (final BaseResponseHandler writer in [
          DefaultResponseHandler(),
          FromResponseHandler(),
          StatsResponseHandler(),
        ]) {
          final Connection connection = aliceClient();
          await writer.process(
              connection, Response()..data = result, LocalLookup());
          expect(connection.writes, [_notOneLine('llookup')],
              reason: '${jsonEncode(result)}, ${writer.runtimeType}');
          expect(connection.closeCount, 0);
        }
      }
    });

    test(
        'when an error\'s text is one line, '
        'then it is written with its code as it is', () async {
      for (final String? text in ['not found', '', null, 'a  b\u2028c']) {
        final Connection connection = aliceClient();
        await DefaultResponseHandler().process(
            connection,
            Response()
              ..isError = true
              ..errorCode = 'AT0015'
              ..errorMessage = text,
            LocalLookup());
        expect(connection.writes, ['error:AT0015:$text\n@alice@']);
      }
    });

    test(
        'when an answer has 10,000,000 characters, '
        'then it is checked and written in a second', () async {
      final Connection connection = aliceClient();
      final response = Response()..data = 'v' * 10000000;
      final watch = Stopwatch()..start();
      await DefaultResponseHandler()
          .process(connection, response, LocalLookup());
      watch.stop();
      expect(
          connection.writes.single.length, 10000000 + 'data:\n@alice@'.length);
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    });
  });
}

/// A new device's connection, which may send an enroll:request.
class _Device extends Connection {
  _Device() : super(InboundConnectionMetadata()..sessionID = '_session');

  @override
  bool isRequestAllowed() => true;
}

/// The passcode in [answered], the answer to otp:get.
String _passcodeIn(String answered) =>
    answered.substring('data:'.length, answered.indexOf('\n'));

/// What each of [loggers] logs, at every level, while [action] runs.
Future<List<LogRecord>> _logged(
    List<AtSignLogger> loggers, Future<void> Function() action) async {
  final List<LogRecord> records = <LogRecord>[];
  final List<Level> before = [for (final l in loggers) l.logger.level];
  final List<StreamSubscription<LogRecord>> subscriptions = [
    for (final l in loggers) l.logger.onRecord.listen(records.add)
  ];
  for (final l in loggers) {
    l.logger.level = Level.ALL;
  }
  try {
    await action();
  } finally {
    for (final s in subscriptions) {
      await s.cancel();
    }
    for (int i = 0; i < loggers.length; i++) {
      loggers[i].logger.level = before[i];
    }
  }
  return records;
}
