import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:at_commons/at_commons.dart';
import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_persistence_secondary_server/hive.dart';
import 'package:at_secondary/src/config/at_config.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_impl.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/server/at_secondary_config.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:at_secondary/src/utils/logging_util.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:at_secondary/src/verb/handler/from_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';
import 'package:at_utils/at_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';
import 'certificate_test_utils.dart';
import 'test_storage.dart';
import 'test_utils.dart';

void main() async {
  late AtKeyValueStore<String, AtData, AtMetaData?> mockKeyStore;
  late FakeSocket mockSocket;

  verbTestsSetUpLogging();

  late AtKeyValueStore<String, AtData, AtMetaData?> keyValueStore;
  setUp(() async {
    mockKeyStore = MockAtKeyValueStore();
    mockSocket = FakeSocket();
    keyValueStore = await setUpFunc(_storageDir);
  });
  group('A group of from verb regex test', () {
    test('test from correct syntax with @', () {
      var command = 'from:$alice';
      var paramsMap = getVerbParam(command);
      expect(paramsMap['atSign'], alice);
    });

    test('test from correct syntax without @', () {
      var command = 'from:alice';
      var paramsMap = getVerbParam(command);
      expect(paramsMap['atSign'], 'alice');
    });

    test('test from correct syntax with emoji', () {
      var command = 'from:@🦄';
      var paramsMap = getVerbParam(command);
      expect(paramsMap['atSign'], '@🦄');
    });

    test('test from correct syntax with double emoji', () {
      var command = 'from:@🦄🦄';
      var paramsMap = getVerbParam(command);
      expect(paramsMap['atSign'], '@🦄🦄');
    });

    test('test from incorrect syntax with emoji', () {
      var command = 'from:@@ 🦄';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });
  });

  group('A group of from verb accept test', () {
    test('test from accept', () {
      var command = 'from:$alice';
      var handler = FromVerbHandler(mockKeyStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: RefusingSecondaryAddressFinder());
      expect(handler.accept(command), true);
    });
    test('test from accept invalid keyword', () {
      var command = 'to:$alice';
      var handler = FromVerbHandler(mockKeyStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: RefusingSecondaryAddressFinder());
      expect(handler.accept(command), false);
    });
    test('test from verb upper case', () {
      var command = 'FROM:$alice';
      command = SecondaryUtil.convertCommand(command);
      var handler = FromVerbHandler(mockKeyStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: RefusingSecondaryAddressFinder());
      expect(handler.accept(command), true);
    });
  });
  group('A group of from verb regex -invalid syntax', () {
    test('test from invalid keyword', () {
      var command = 'form:$alice';
      expect(
          () => getVerbParam(command),
          throwsA(predicate((dynamic e) =>
              e is InvalidSyntaxException && e.message == 'Syntax Exception')));
    });
  });

  group('A group of from verb handler tests', () {
    test('test from verb handler getVerb', () {
      var verbHandler = FromVerbHandler(keyValueStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: RefusingSecondaryAddressFinder());
      var verb = verbHandler.getVerb();
      expect(verb is From, true);
    });

    test('test from verb handler from atsign contains @', () async {
      var verbHandler = FromVerbHandler(keyValueStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: RefusingSecondaryAddressFinder());
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      var inBoundSessionId = '123';
      var atConnection = InboundConnectionImpl(mockSocket, inBoundSessionId);
      var verbParams = HashMap<String, String>();
      verbParams.putIfAbsent('atSign', () => alice);
      var response = Response();
      await verbHandler.processVerb(response, verbParams, atConnection);
      expect(response.data!.startsWith('data:$inBoundSessionId$alice'), true);
      var connectionMetadata =
          atConnection.metaData as InboundConnectionMetadata;
      expect(connectionMetadata.self, true);
    });

    test('test from verb handler from atsign does not contain @', () async {
      var verbHandler = FromVerbHandler(keyValueStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: RefusingSecondaryAddressFinder());
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      var inBoundSessionId = '123';
      var atConnection = InboundConnectionImpl(mockSocket, inBoundSessionId);
      var verbParams = HashMap<String, String>();
      verbParams.putIfAbsent('atSign', () => 'alice');
      var response = Response();
      await verbHandler.processVerb(response, verbParams, atConnection);
      expect(response.data!.startsWith('data:$inBoundSessionId$alice'), true);
      expect(response.data!.split(':')[2], isNotNull);
      var connectionMetadata =
          atConnection.metaData as InboundConnectionMetadata;
      expect(connectionMetadata.self, true);
    });
  });

  group('A from verb on a connection that has authenticated', () {
    late FromVerbHandler verbHandler;
    late _ClosableConnection connection;

    setUp(() {
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      verbHandler = FromVerbHandler(keyValueStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: RefusingSecondaryAddressFinder());
      connection = _ClosableConnection();
    });

    test('A connection stays bound to the atSign it proved', () async {
      connection.metaData
        ..from = true
        ..fromAtSign = '@chuck'.toAtsign()
        ..isPolAuthenticated = true;

      await verbHandler.process('from:@carol', connection);

      expect(connection.lastWrittenData, startsWith('error:AT0009'));
      expect(connection.closed, isTrue);
      expect(connection.metaData.fromAtSign, '@chuck'.toAtsign());
      expect(connection.metaData.isPolAuthenticated, isTrue);
    });

    test('An owner connection stays bound to its atSign', () async {
      connection.metaData
        ..self = true
        ..isAuthenticated = true;

      await verbHandler.process('from:@chuck', connection);

      expect(connection.lastWrittenData, startsWith('error:AT0009'));
      expect(connection.closed, isTrue);
      expect(connection.metaData.from, isFalse);
      expect(connection.metaData.fromAtSign, isNull);
    });

    test('a from: run by another verb, as batch runs it, is refused', () async {
      connection.metaData.isAuthenticated = true;
      final verbParams = HashMap<String, String>()
        ..[AtConstants.atSign] = '@chuck';

      await expectLater(
          verbHandler.processVerb(Response(), verbParams, connection),
          throwsA(isA<UnAuthorizedException>()));
      expect(connection.metaData.from, isFalse);
      expect(connection.metaData.fromAtSign, isNull);
    });

    group(
        'A from: naming the atSign the connection proved is answered as before',
        () {
      test('on an owner connection', () async {
        connection.metaData
          ..self = true
          ..isAuthenticated = true;

        await verbHandler.process('from:@alice', connection);

        expect(connection.lastWrittenData, startsWith('data:'));
        expect(connection.closed, isFalse);
        expect(connection.metaData.isAuthenticated, isTrue);
      });
    });

    test(
        'Given a pol connection which proved @chuck, when it sends from:@chuck, '
        'then it is not refused and goes on to the atDirectory lookup',
        () async {
      expect(AtSecondaryConfig.clientCertificateRequired, isTrue);
      connection.metaData
        ..from = true
        ..fromAtSign = '@chuck'.toAtsign()
        ..isPolAuthenticated = true;
      final atDirectory = MockSecondaryAddressFinder();
      when(() => atDirectory.findSecondary('@chuck'.toAtsign())).thenAnswer(
          (_) async => throw SecondaryNotFoundException(
              'No entry in atDirectory for @chuck'));
      final handler = FromVerbHandler(keyValueStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: atDirectory);

      await expectLater(handler.process('from:@chuck', connection),
          throwsA(isA<SecondaryNotFoundException>()));

      verify(() => atDirectory.findSecondary('@chuck'.toAtsign())).called(1);
      expect(connection.lastWrittenData ?? '',
          isNot(startsWith('error:AT0009')));
      expect(connection.closed, isFalse);
      expect(connection.metaData.fromAtSign, '@chuck'.toAtsign());
      expect(connection.metaData.isPolAuthenticated, isTrue);
    });

    test('a from: before authentication may be sent again', () async {
      await verbHandler.process('from:@alice', connection);
      await verbHandler.process('from:@alice', connection);

      expect(connection.lastWrittenData, startsWith('data:'));
      expect(connection.closed, isFalse);
      expect(connection.metaData.self, isTrue);
    });
  });

  group('A from: naming another atSign', () {
    final Atsign nairobi = '@nairobi'.toAtsign();
    late MockSecondaryAddressFinder atDirectory;
    late FromVerbHandler verbHandler;

    setUp(() {
      expect(AtSecondaryConfig.clientCertificateRequired, isTrue);
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      atDirectory = MockSecondaryAddressFinder();
      when(() => atDirectory.findSecondary(nairobi)).thenAnswer((_) async =>
          at_lookup.SecondaryAddress('nairobi.example.com', 1234));
      verbHandler = FromVerbHandler(keyValueStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: atDirectory);
    });

    const host = 'nairobi.example.com';
    final presenting = <String, SecureSocket Function()>{
      'subject': () => socketPresenting(subject: host),
      'common name': () => socketPresenting(commonName: host),
      'subjectAlternativeName': () => socketPresenting(sans: [host]),
    };
    for (final MapEntry(key: field, value: socket) in presenting.entries) {
      test(
          'Given a peer certificate whose $field is the host the atDirectory '
          'gives for @nairobi, when from:@nairobi is sent, then it is '
          'answered with a proof: challenge', () async {
        final connection = _PeerConnection(socket());

        await verbHandler.process('from:@nairobi', connection);

        verify(() => atDirectory.findSecondary(nairobi)).called(1);
        expect(connection.lastWrittenData, startsWith('data:proof:'));
        expect(connection.metaData.fromAtSign, nairobi);
      });
    }

    test(
        'Given a peer certificate for another host, when from:@nairobi is '
        'sent, then it is refused with Certificate Verification Failed',
        () async {
      const elsewhere = 'elsewhere.example.com';
      final connection = _PeerConnection(socketPresenting(
          subject: elsewhere, commonName: elsewhere, sans: [elsewhere]));

      await expectLater(
          verbHandler.process('from:@nairobi', connection),
          throwsA(isA<UnAuthenticatedException>().having((e) => e.message,
              'message', contains('Certificate Verification Failed'))));

      verify(() => atDirectory.findSecondary(nairobi)).called(1);
      expect(connection.lastWrittenData, isNull);
      expect(connection.metaData.fromAtSign, isNull);
    });
  });

  // Catalogue: features/authentication/from_certificate_first.feature
  group(
      'A from: naming another atSign proves its certificate before the block '
      'list is read', () {
    const bobsHost = 'bob.example.com';
    late FromVerbHandler verbHandler;

    setUp(() {
      expect(AtSecondaryConfig.clientCertificateRequired, isTrue);
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      final atDirectory = MockSecondaryAddressFinder();
      when(() => atDirectory.findSecondary(bob))
          .thenAnswer((_) async => at_lookup.SecondaryAddress(bobsHost, 1234));
      verbHandler = FromVerbHandler(keyValueStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: atDirectory);
    });

    /// What [connection] is sent for `from:@bob`, a refusal being written as
    /// the atServer's exception handling writes it.
    Future<String?> answerTo(_PeerConnection connection) async {
      try {
        await verbHandler.process('from:$bob', connection);
      } on Exception catch (e) {
        await GlobalExceptionHandler.getInstance()
            .handle(e, atConnection: connection);
      }
      return connection.lastWrittenData;
    }

    test(
        'A from: with no acceptable certificate is answered the same, blocked '
        'or not', () async {
      final blockList = AtConfig(keyValueStore, alice);
      final unacceptable = <String, SecureSocket Function()>{
        'no certificate': socketPresentingNone,
        'a certificate for another host': () =>
            socketPresenting(sans: ['elsewhere.example.com']),
      };
      for (final MapEntry(key: presented, value: socket)
          in unacceptable.entries) {
        await blockList.removeFromBlockList({bob});
        final unlisted = _PeerConnection(socket());
        final unlistedAnswer = await answerTo(unlisted);

        await blockList.addToBlockList({bob});
        final listed = _PeerConnection(socket());
        final listedAnswer = await answerTo(listed);

        expect(listedAnswer,
            'error:AT0401-Exception: Certificate Verification Failed\n@',
            reason: presented);
        expect(listedAnswer, unlistedAnswer, reason: presented);
        expect(listed.closed, isTrue, reason: presented);
        expect(unlisted.closed, isTrue, reason: presented);
      }
    });

    test('A blocked atSign that proves its certificate is refused as blocked',
        () async {
      await AtConfig(keyValueStore, alice).addToBlockList({bob});
      final connection = _PeerConnection(socketPresenting(sans: [bobsHost]));

      expect(await answerTo(connection),
          'error:AT0013-Exception: Unable to connect\n@');
      expect(connection.closed, isTrue);
      expect(connection.metaData.fromAtSign, isNull);
    });
  });

  group('A from verb clientConfig', () {
    /// The metadata of a connection after `from:` with [clientConfig].
    Future<InboundConnectionMetadata> metadataAfter(
        Map<String, Object?> clientConfig) async {
      final verbHandler = FromVerbHandler(keyValueStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: RefusingSecondaryAddressFinder());
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      final atConnection = InboundConnectionImpl(mockSocket, '123');
      final verbParams = HashMap<String, String>()
        ..[AtConstants.atSign] = alice.toString()
        ..[AtConstants.clientConfig] = jsonEncode(clientConfig);
      await verbHandler.processVerb(Response(), verbParams, atConnection);
      return atConnection.metaData as InboundConnectionMetadata;
    }

    test('is kept as sent when it is well formed', () async {
      final metadata = await metadataAfter({
        AtConstants.version: '3.0.38',
        AtConstants.clientId: '0f3e5a2c-1b7d-4c8e-9f60-2a4b6c8d0e1f',
        AtConstants.appName: 'wavi',
        AtConstants.appVersion: '1.2.3',
        AtConstants.platform: 'macos',
      });
      expect(metadata.clientVersion, '3.0.38');
      expect(metadata.clientId, '0f3e5a2c-1b7d-4c8e-9f60-2a4b6c8d0e1f');
      expect(metadata.appName, 'wavi');
      expect(metadata.appVersion, '1.2.3');
      expect(metadata.platform, 'macos');
    });

    test('is escaped before it goes into the log prefix', () async {
      // These fields prefix every log line for the connection.
      final metadata = await metadataAfter({
        AtConstants.clientId: 'x\nyy',
        AtConstants.appName: 'a\rb',
        AtConstants.appVersion: '\x1b[2J',
        AtConstants.platform: 'p\u0085',
      });
      final String prefix = AtSignLogger('test')
          .getAtConnectionLogMessage(metadata, 'RCVD: noop:0');
      expect(prefix, isNot(matches(RegExp(r'[\x00-\x1f\x7f-\x9f]'))));
      expect(metadata.clientId, r'x\nyy');
      expect(metadata.appName, r'a\rb');
      expect(metadata.appVersion, r'\x1b[2J');
      expect(metadata.platform, r'p\x85');
    });

    test('is cut to a bounded length', () async {
      final metadata = await metadataAfter({AtConstants.appName: 'a' * 5000});
      expect(metadata.appName, '${'a' * 64} [truncated, 4936 more chars]');
    });

    test('a field that is not a string is ignored, not a TypeError', () async {
      final metadata = await metadataAfter({
        AtConstants.version: 3,
        AtConstants.clientId: 42,
        AtConstants.appName: ['wavi'],
        AtConstants.appVersion: {'major': 1},
        AtConstants.platform: true,
      });
      expect(metadata.clientVersion,
          AtConnectionMetaData.clientVersionNotAvailable);
      expect(metadata.clientId, isNull);
      expect(metadata.appName, isNull);
      expect(metadata.appVersion, isNull);
      expect(metadata.platform, isNull);
    });

    test('a version that does not parse is ignored', () async {
      // GlobalExceptionHandler parses it to format an error, and would throw.
      final metadata =
          await metadataAfter({AtConstants.version: 'not-a-version'});
      expect(metadata.clientVersion,
          AtConnectionMetaData.clientVersionNotAvailable);
    });

    test('without a version leaves the version not available', () async {
      final metadata = await metadataAfter({AtConstants.clientId: 'c'});
      expect(metadata.clientVersion,
          AtConnectionMetaData.clientVersionNotAvailable);
      expect(metadata.clientId, 'c');
    });
  });

  group('A group of from verb handler with configuration test', () {
    test('test from verb handler to allow fromAtSign ', () async {
      var verbHandler = FromVerbHandler(keyValueStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: RefusingSecondaryAddressFinder());
      await AtConfig(
              keyValueStore, AtSecondaryServerImpl.getInstance().currentAtSign)
          .addToBlockList({'@bob'});
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      var inBoundSessionId = '123';
      var atConnection = InboundConnectionImpl(mockSocket, inBoundSessionId);
      var verbParams = HashMap<String, String>();
      verbParams.putIfAbsent('atSign', () => alice);
      var response = Response();
      await verbHandler.processVerb(response, verbParams, atConnection);
      expect(response.data!.startsWith('data:$inBoundSessionId$alice'), true);
      expect(response.data!.split(':')[2], isNotNull);
      var connectionMetadata =
          atConnection.metaData as InboundConnectionMetadata;
      expect(connectionMetadata.self, true);
    });

    test('test from verb handler to block fromAtSign ', () async {
      final atDirectory = MockSecondaryAddressFinder();
      when(() => atDirectory.findSecondary(bob)).thenAnswer(
          (_) async => at_lookup.SecondaryAddress('bob.example.com', 1234));
      var verbHandler = FromVerbHandler(keyValueStore,
          commitLog: atCommitLog,
          accessLog: atAccessLog,
          secondaryAddressFinder: atDirectory);
      await AtConfig(
              keyValueStore, AtSecondaryServerImpl.getInstance().currentAtSign)
          .addToBlockList({'@bob'});
      AtSecondaryServerImpl.getInstance().currentAtSign = alice;
      var atConnection =
          _PeerConnection(socketPresenting(sans: ['bob.example.com']));
      var verbParams = HashMap<String, String>();
      verbParams.putIfAbsent('atSign', () => '@bob');
      var response = Response();
      expect(
          () async =>
              await verbHandler.processVerb(response, verbParams, atConnection),
          throwsA(isA<BlockedConnectionException>()));
    });
  });

  tearDownAll(() async => await tearDownFunc());

  if (Directory(_storageDir).existsSync()) {
    Directory(_storageDir).deleteSync(recursive: true);
  }
}

/// A [DummyInboundConnection] that records whether it was closed.
class _ClosableConnection extends DummyInboundConnection {
  bool closed = false;

  @override
  Future<void> close() async {
    closed = true;
  }
}

/// A [DummyInboundConnection] over the socket [underlying], recording whether
/// it was closed.
class _PeerConnection extends DummyInboundConnection {
  _PeerConnection(this.underlying);

  @override
  final SecureSocket underlying;

  bool closed = false;

  @override
  Future<void> close() async {
    closed = true;
  }
}

final String _storageDir = testStoragePath('test/hive');
final HiveAtPersistenceFactory _fromTestFactory = HiveAtPersistenceFactory();

Future<AtKeyValueStore<String, AtData, AtMetaData?>> setUpFunc(
    storageDir) async {
  final bundle = await _fromTestFactory.initialize(
    alice,
    HivePersistenceConfig(
      storagePath: storageDir,
      commitLogPath: storageDir,
      accessLogPath: storageDir,
      notificationStoragePath: storageDir,
    ),
  );

  AtSecondaryServerImpl.getInstance().currentAtSign = alice;
  atCommitLog = bundle.keyValueStore.commitLog!;
  atAccessLog = bundle.accessLog!;
  AtSecondaryServerImpl.getInstance().commitLog = atCommitLog;
  AtSecondaryServerImpl.getInstance().accessLog = atAccessLog;
  return bundle.keyValueStore;
}

Future<void> tearDownFunc() async {
  await _fromTestFactory.close();
  var isExists = await Directory(_storageDir).exists();
  if (isExists) {
    Directory(_storageDir).deleteSync(recursive: true);
  }
}
