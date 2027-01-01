// Test setup conventions. Each test file opens persistence against a
// per-process Hive box keyed by `sha-of-atSign`, so the factory is
// file-scoped: open it in `setUpAll`, close it in `tearDownAll`.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:at_commons/at_commons.dart';
import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_persistence_secondary_server/hive.dart';
import 'package:at_persistence_secondary_server/sqlite.dart';
import 'package:at_secondary/src/caching/cache_manager.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_impl.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_manager.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_pool.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client_manager.dart';
import 'package:at_secondary/src/connection/outbound/outbound_connection.dart';
import 'package:at_secondary/src/enroll/enrollment_manager.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:at_secondary/src/notification/monitor_sink.dart';
import 'package:at_secondary/src/notification/notification_manager_impl.dart';
import 'package:at_secondary/src/notification/notify_connection_pool.dart';
import 'package:at_secondary/src/notification/stats_notification_service.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/telemetry/at_server_telemetry.dart';
import 'package:at_secondary/src/telemetry/enrollment_telemetry.dart';
import 'package:at_secondary/src/telemetry/notification_telemetry.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_utils/at_logger.dart';
import 'package:crypton/crypton.dart';
import 'package:mocktail/mocktail.dart';
import 'package:uuid/uuid.dart';

import 'test_storage.dart';

class MockAtCommitLog extends Mock implements AtCommitLog {}

class MockAtAccessLog extends Mock implements AtAccessLog {}

class MockAtKeyValueStore extends Mock
    implements AtKeyValueStore<String, AtData, AtMetaData?> {
  @override
  List<Future Function(String key, {required bool skipCommit})> preRemoveHooks =
      [];
  @override
  List<Future Function(String key, {required bool skipCommit})>
      postRemoveHooks = [];
}

class MockAtNotificationKeystore extends Mock
    implements HiveAtNotificationKeystore {}

class MockNotifyConnectionsPool extends Mock implements NotifyConnectionsPool {}

class MockOutboundClient extends Mock implements OutboundClient {}

class MockOutboundClientManager extends Mock implements OutboundClientManager {}

class MockNotificationManager extends Mock implements NotificationManager {}

class MockStatsNotificationService extends Mock
    implements StatsNotificationService {
  @override
  Future<void> writeStatsToMonitor(
      {String? latestCommitID, String? operationType}) async {}
}

class MockAtCacheManager extends Mock implements AtCacheManager {}

class MockSecondaryAddressFinder extends Mock
    implements at_lookup.SecondaryAddressFinder {}

/// A finder which refuses every lookup, so that a unit test needing an answer
/// supplies a finder of its own.
class RefusingSecondaryAddressFinder
    implements at_lookup.SecondaryAddressFinder {
  @override
  Future<at_lookup.SecondaryAddress> findSecondary(String atSign,
          {Duration? timeout}) async =>
      throw StateError('No address for $atSign: a unit test must supply its'
          ' own SecondaryAddressFinder');
}

class MockInboundConnection extends Mock implements InboundConnection {}

class FakeInboundConnection extends Fake implements InboundConnectionImpl {
  final FakeSocket socket;
  final InboundConnectionMetadata metadata;

  /// Every write the server-side code performs on this connection.
  final writes = <String>[];

  /// How many times the server-side code has closed this connection.
  int closeCount = 0;

  FakeInboundConnection(this.socket, this.metadata);

  @override
  Socket get underlying => socket;

  @override
  InboundConnectionMetadata get metaData => metadata;

  @override
  bool isInValid() {
    return false;
  }

  @override
  Future<void> write(String data) async {
    writes.add(data);
  }

  @override
  Future<void> close() async {
    closeCount++;
  }
}

class MockInboundConnectionPool extends Mock implements InboundConnectionPool {}

/// A monitor feed that keeps every notification it is pushed, writing none.
class RecordingMonitorSink implements MonitorSink {
  /// A feed for [connection], or for a connection of its own.
  RecordingMonitorSink([InboundConnection? connection])
      : connection = connection ?? DummyInboundConnection();

  @override
  final InboundConnection connection;

  /// Every notification pushed to this feed, in order.
  final List<AtNotification> pushed = <AtNotification>[];

  bool closed = false;

  @override
  Future<void> get idle => Future<void>.value();

  @override
  int get queued => 0;

  @override
  void push(AtNotification n, {LivePushReport? report}) {
    pushed.add(n);
    report?.settle(report.expect(), null);
  }

  @override
  void close() => closed = true;
}

class MockInboundConnectionManager extends Mock
    implements InboundConnectionManager {}

class MockOutboundConnectionFactory extends Mock
    implements OutboundConnectionFactory {}

class MockOutboundConnection extends Mock implements OutboundSocketConnection {}

class MockSecureSocket extends Mock implements SecureSocket {}

class MockEnrollmentManager extends Mock implements EnrollmentManager {}

class FakeSocket extends Fake implements Socket {
  Completer completer = Completer();
  final _controller = StreamController<Uint8List>();
  bool closeCalled = false;

  void addData(String data) => _controller.add(utf8.encode(data));

  @override
  Future get done => completer.future;

  @override
  InternetAddress get remoteAddress => InternetAddress('127.0.0.1');

  @override
  int get remotePort => 9999;

  @override
  InternetAddress get address => InternetAddress('127.0.0.1');

  @override
  int get port => 5555;

  @override
  bool setOption(SocketOption option, bool enabled) => true;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future<void> close() async {
    closeCalled = true;
  }
}

class MockStreamSubscription<T> extends Mock implements StreamSubscription<T> {}

Atsign alice = '@alice'.toAtsign();
Atsign bob = '@bob'.toAtsign();
var bobHost = "domain.testing.bob.bob.bob";
var bobPort = 12345;
var bobServerSigningKeypair = RSAKeypair.fromRandom();

var bobOriginalPublicKeypair = RSAKeypair.fromRandom();

/// A session name of the form @bob's atServer issues to [alice]'s.
final String mockSessionName = '_6b1d0c4e-7a2f-4c8e-9d35-2f1a8b4c6e90$alice';

late AtData bobOriginalPublicKeyAtData;
late String bobOriginalPublicKeyAsJson;

var cachedBobsPublicKeyName = 'cached:public:publickey@bob';

late AtKeyValueStore<String, AtData, AtMetaData?> keyValueStore;
late AtCacheManager cacheManager;
late MockOutboundClientManager mockOutboundClientManager;
late OutboundClient outboundClientWithHandshake;
late OutboundClient outboundClientWithoutHandshake;
late MockOutboundConnectionFactory mockOutboundConnectionFactory;
late MockOutboundConnection mockOutboundConnection;
late MockSecondaryAddressFinder mockSecondaryAddressFinder;
late MockSecureSocket mockSecureSocket;
late DummyInboundConnection inboundConnection;
late AtNotificationKeystore notifStore;
late NotificationManager notificationManager;

/// The telemetry [notificationManager] reports through, off until a test
/// enables it.
late AtServerTelemetry serverTelemetry;
late MockStatsNotificationService statsNotificationService;
late EnrollmentManager enMgr;

/// The socket callbacks registered by one generation of mocks, meaning
/// one [verbTestsSetUp] call.
class MockSocketListener {
  late Function(dynamic data) onData;
  late Function() onDone;
  late Function(Exception e, StackTrace st) onError;
}

MockSocketListener _currentSocketListener = MockSocketListener();

/// The current generation's socket `onData`; test files push mock
/// responses through it.
Function(dynamic data) get socketOnDataFn => _currentSocketListener.onData;

Function() get socketOnDoneFn => _currentSocketListener.onDone;

Function(Exception e, StackTrace st) get socketOnErrorFn =>
    _currentSocketListener.onError;

String storageDir = testStoragePath('unit_test_storage');
AtCommitLog atCommitLog = MockAtCommitLog();
AtAccessLog atAccessLog = MockAtAccessLog();

/// Creates and persists an approved enrollment record directly, so none
/// of the enroll verb handler's other side effects happen.
Future<String> createAndPersistAnEnrollment(
  String app,
  String device,
  Map<String, String> namespaces,
) async {
  final id = Uuid().v4();
  final key = enMgr.buildEnrollmentKey(id);
  final enrollJson = {
    'sessionId': '123',
    'appName': app,
    'deviceName': device,
    'namespaces': namespaces,
    'apkamPublicKey': 'testPublicKeyValue',
    'requestType': 'newEnrollment',
    'approval': {'state': 'approved'}
  };
  await keyValueStore.put(
    key,
    AtData()..data = jsonEncode(enrollJson),
    skipCommit: true,
  );
  return id;
}

AtSecondaryServerImpl get atServer => AtSecondaryServerImpl.getInstance();

void verbTestsSetUpLogging() {
  AtSignLogger.root_level = 'shout';
  AtSignLogger.defaultLoggingHandler = AtSignLogger.stdErrLoggingHandler;
}

verbTestsSetUpAll() async {
  verbTestsSetUpLogging();
}

/// Wires the server and the test globals to a fresh store for [alice] on
/// [backend].
verbTestsSetUp(
    {AtPersistenceBackendId backend = AtPersistenceBackendId.hive}) async {
  verbTestsSetUpLogging();
  final (AtPersistenceFactory factory, AtPersistenceConfig config) =
      switch (backend) {
    AtPersistenceBackendId.hive => (
        HiveAtPersistenceFactory(),
        HivePersistenceConfig(
          storagePath: storageDir,
          commitLogPath: storageDir,
          accessLogPath: storageDir,
          notificationStoragePath: storageDir,
        )
      ),
    AtPersistenceBackendId.sqlite => (
        SqliteAtPersistenceFactory(),
        SqlitePersistenceConfig(storagePath: storageDir)
      ),
  };
  atServer.persistenceFactory = factory;
  final bundle = await factory.initialize(alice, config);

  atServer.commitLog = atCommitLog = bundle.keyValueStore.commitLog!;
  atServer.accessLog = atAccessLog = bundle.accessLog!;
  keyValueStore = bundle.keyValueStore;

  // NOTE each stub closure captures a local, so one `verbTestsSetUp` call's
  // mocks form a self-consistent generation.
  final socketListener = _currentSocketListener = MockSocketListener();

  final addressFinder = mockSecondaryAddressFinder =
      MockSecondaryAddressFinder();
  when(() => addressFinder.findSecondary(bob)).thenAnswer((_) async {
    return at_lookup.SecondaryAddress(bobHost, bobPort);
  });

  final outboundConnection = mockOutboundConnection = MockOutboundConnection();
  when(() => outboundConnection.closed)
      .thenAnswer((_) => Completer<void>().future);
  final outboundConnectionFactory =
      mockOutboundConnectionFactory = MockOutboundConnectionFactory();
  when(() => outboundConnectionFactory.createOutboundConnection(
      bobHost, bobPort, bob)).thenAnswer((invocation) async {
    return outboundConnection;
  });

  inboundConnection = DummyInboundConnection();
  registerFallbackValue(inboundConnection);
  atServer.inboundConnectionManager =
      InboundConnectionManager(serverAtSign: alice, poolSize: 5);

  final clientWithHandshake = outboundClientWithHandshake = OutboundClient(
    inboundConnection,
    bob,
    addressFinder,
    true,
    outboundConnectionFactory,
  )
    ..notifyTimeoutMillis = 100
    ..lookupTimeoutMillis = 100
    ..toHost = bobHost
    ..toPort = bobPort.toString()
    ..productionMode = false;
  final clientWithoutHandshake =
      outboundClientWithoutHandshake = OutboundClient(
    inboundConnection,
    bob,
    addressFinder,
    false,
    outboundConnectionFactory,
  )
    ..notifyTimeoutMillis = 100
    ..lookupTimeoutMillis = 100
    ..toHost = bobHost
    ..toPort = bobPort.toString()
    ..productionMode = false;

  final clientManager = mockOutboundClientManager = MockOutboundClientManager();
  when(() => clientManager.getClient(bob, any(), handshakeRequired: true))
      .thenAnswer((_) async {
    await clientWithHandshake.connect();
    return clientWithHandshake;
  });
  when(() => clientManager.getClient(bob, any(), handshakeRequired: false))
      .thenAnswer((_) async {
    await clientWithoutHandshake.connect();
    return clientWithoutHandshake;
  });

  AtConnectionMetaData outboundConnectionMetadata =
      OutboundConnectionMetadata();
  outboundConnectionMetadata.sessionID = 'mock-session-id';
  when(() => outboundConnection.metaData)
      .thenReturn(outboundConnectionMetadata);

  final secureSocket = mockSecureSocket = MockSecureSocket();
  when(() => outboundConnection.underlying).thenAnswer((_) => secureSocket);
  when(() => outboundConnection.isInValid()).thenReturn(false);
  when(() => outboundConnection.close()).thenAnswer((_) async => {});

  when(() => secureSocket.listen(
        any(),
        onDone: any(named: "onDone"),
        onError: any(named: "onError"),
      )).thenAnswer((Invocation invocation) {
    socketListener.onData = invocation.positionalArguments[0];
    socketListener.onDone = invocation.namedArguments[#onDone];
    socketListener.onError = invocation.namedArguments[#onError];

    return MockStreamSubscription();
  });

  notifStore = atServer.notificationKeystore = bundle.notificationKeystore!;

  notificationManager = atServer.notificationManager = NotificationManager(
      alice,
      notifStore,
      NotifyConnectionsPool(addressFinder, outboundConnectionFactory),
      telemetry: NotificationTelemetry(
          serverTelemetry = AtServerTelemetry(heartbeatInterval: null)));
  registerFallbackValue(AtNotificationBuilder().build());

  cacheManager = atServer.cacheManager = AtCacheManager(
    alice,
    keyValueStore,
    clientManager,
    notificationManager,
  );

  AtSecondaryServerImpl.getInstance().keyValueStore = keyValueStore;
  AtSecondaryServerImpl.getInstance().outboundClientManager = clientManager;
  AtSecondaryServerImpl.getInstance().currentAtSign = alice;
  AtSecondaryServerImpl.getInstance().signingKey =
      bobServerSigningKeypair.privateKey.toString();

  AtSecondaryServerImpl.getInstance().enrollmentManager = enMgr =
      EnrollmentManager(keyValueStore, alice,
          telemetry: EnrollmentTelemetry(serverTelemetry));
  enMgr.logger.level = 'shout';
  keyValueStore.preRemoveHooks.add(enMgr.preRemoveHook);
  keyValueStore.postRemoveHooks.add(enMgr.postRemoveHook);

  AtSecondaryServerImpl.getInstance().gatekeeper = Gatekeeper()
    ..onAdmissionLost = cacheManager.deleteCopiesNotReached;

  DateTime now = DateTime.now().toUtcMillisecondsPrecision();
  bobOriginalPublicKeyAtData = AtData();
  bobOriginalPublicKeyAtData.data =
      bobOriginalPublicKeypair.publicKey.toString();
  bobOriginalPublicKeyAtData.metaData = AtMetaData()
    ..ttr = -1
    ..createdAt = now
    ..updatedAt = now;
  final publicKeyAsJson = bobOriginalPublicKeyAsJson =
      SecondaryUtil.prepareResponseData('all', bobOriginalPublicKeyAtData,
          key: 'public:publickey$bob')!;
  bobOriginalPublicKeyAtData =
      AtData().fromJson(jsonDecode(publicKeyAsJson));

  when(() => outboundConnection.write(any()))
      .thenAnswer((Invocation invocation) async {
    socketListener.onData('error:AT0001-Mock exception : '
            'No mock response defined for request '
            '[${invocation.positionalArguments[0]}]\n$alice@'
        .codeUnits);
  });
  when(() => outboundConnection.write('from:$alice\n'))
      .thenAnswer((Invocation invocation) async {
    socketListener.onData(
        "data:proof:$mockSessionName:server-challenge-text\n@"
            .codeUnits); // actual challenge is different, of course, but not important for unit tests
  });
  when(() => outboundConnection.write('pol\n'))
      .thenAnswer((Invocation invocation) async {
    socketListener.onData("$alice@".codeUnits);
  });
  when(() => outboundConnection.write('lookup:all:publickey@bob\n'))
      .thenAnswer((Invocation invocation) async {
    socketListener.onData("data:$publicKeyAsJson\n$alice@".codeUnits);
  });

  statsNotificationService = MockStatsNotificationService();
}

Future<void> verbTestsTearDown() async {
  keyValueStore.preRemoveHooks.clear();
  keyValueStore.postRemoveHooks.clear();
  // NOTE the manager must be closed, as the server's own stop() does, or an
  // undelivered notification is retried for the rest of the file.
  await notificationManager.close();
  await serverTelemetry.shutdown();
  await atServer.persistenceFactory.close();
  var isExists = await Directory(storageDir).exists();
  if (isExists) {
    Directory(storageDir).deleteSync(recursive: true);
  }
}

/// A WebSocket text frame carrying [text], the last of its message when
/// [ended].
Uint8List webSocketTextFrame(String text, {bool ended = true}) {
  final List<int> payload = utf8.encode(text);
  // NOTE a mask of zeros leaves the payload as it is.
  return (BytesBuilder()
        ..add(<int>[ended ? 0x81 : 0x01, 0xff])
        ..add((ByteData(8)..setUint64(0, payload.length)).buffer.asUint8List())
        ..add(<int>[0, 0, 0, 0])
        ..add(payload))
      .takeBytes();
}

final Random testUtilsRandom = Random();

Map decodeResponse(String sentToClient) {
  return jsonDecode(
      sentToClient.substring('data:'.length, sentToClient.indexOf('\n')));
}

List decodeResponseAsList(String serverResponse) {
  return List<String>.from(jsonDecode(
      serverResponse.substring('data:'.length, serverResponse.indexOf('\n'))));
}

Future<AtData> createRandomKeyStoreEntry(String owner, String keyName,
    AtKeyValueStore<String, AtData, AtMetaData?> keyValueStore,
    {String? data, Metadata? commonsMetadata, DateTime? refreshAt}) async {
  AtData entry = createRandomAtData(owner,
      data: data, commonsMetadata: commonsMetadata, refreshAt: refreshAt);
  await keyValueStore.put(keyName, entry);
  return (await keyValueStore.get(keyName))!;
}

AtData createRandomAtData(String owner,
    {String? data, Metadata? commonsMetadata, DateTime? refreshAt}) {
  AtData atData = AtData();
  atData.data = data;
  atData.data ??= createRandomString(100);
  atData.metaData = createRandomAtMetaData(owner,
      commonsMetadata: commonsMetadata, refreshAt: refreshAt);
  return atData;
}

Metadata createRandomCommonsMetadata({bool noNullsPlease = false}) {
  Metadata md = Metadata();

  md.isEncrypted = createRandomBoolean();
  md.isBinary = createRandomBoolean();
  md.encoding = createRandomString(5);
  md.pubKeyCS = createRandomString(5);
  md.sharedKeyEnc = createRandomString(10);
  md.dataSignature = createRandomString(7);
  md.ccd = createRandomBoolean();
  md.ttl = createRandomPositiveInt();
  md.ttb = createRandomPositiveInt();
  md.ttr = createRandomPositiveInt();
  md.encKeyName = createRandomString(6);
  md.encAlgo = createRandomString(3);
  md.ivNonce = createRandomString(5);
  md.skeEncKeyName = createRandomString(6);
  md.skeEncAlgo = createRandomString(3);
  md.pubKeyHash = PublicKeyHash(createRandomString(6), createRandomString(5));
  md.immutable = createRandomBoolean();

  return md;
}

AtMetaData createRandomAtMetaData(String owner,
    {Metadata? commonsMetadata, DateTime? refreshAt}) {
  late AtMetaData md;

  if (!owner.startsWith('@')) {
    throw IllegalArgumentException('Invalid owner atSign $owner');
  }

  if (commonsMetadata != null) {
    md = AtMetaData.fromCommonsMetadata(commonsMetadata, owner);
  } else {
    md = AtMetaData();
    md.isEncrypted = createRandomNullableBoolean();
    md.isBinary = createRandomNullableBoolean();
    md.encoding = createRandomString(5);
    md.pubKeyCS = createRandomString(5);
    md.sharedKeyEnc = createRandomString(10);
    md.encKeyName = createRandomString(10);
    md.dataSignature = createRandomString(7);
    md.isCascade = createRandomNullableBoolean();
    md.ttl = createRandomNullablePositiveInt();
    md.ttb = createRandomNullablePositiveInt();
    md.ttr = createRandomNullablePositiveInt();
    md.pubKeyHash = PublicKeyHash(createRandomString(6), createRandomString(4));
  }

  if (refreshAt != null) {
    md.refreshAt = refreshAt;
  }

  md.createdBy = owner;
  md.updatedBy = owner;
  DateTime now = DateTime.now().toUtcMillisecondsPrecision();
  md.createdAt = now;
  md.updatedAt = now;

  return md;
}

int createRandomPositiveInt({int maxInclusive = 100000}) {
  if (testUtilsRandom.nextInt(5) == 0) {
    return 0;
  }
  return testUtilsRandom.nextInt(maxInclusive) + 1;
}

int? createRandomNullablePositiveInt(
    {int minInclusive = 100, int maxInclusive = 100000}) {
  if (testUtilsRandom.nextInt(2) == 0) {
    return null;
  }
  if (testUtilsRandom.nextInt(5) == 0) {
    return 0;
  }
  return testUtilsRandom.nextInt(maxInclusive - minInclusive) + minInclusive;
}

bool? createRandomNullableBoolean() {
  int i = testUtilsRandom.nextInt(3);
  if (i == 0) return null;
  if (i == 1) return false;
  return true;
}

bool createRandomBoolean() {
  int i = testUtilsRandom.nextInt(2);
  return (i == 1);
}

const String characters =
    '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_';

String createRandomString(int length) {
  return String.fromCharCodes(Iterable.generate(
      length,
      (index) =>
          characters.codeUnitAt(testUtilsRandom.nextInt(characters.length))));
}

const List<String> unauthenticatedTopLevelCommands = [
  'from:@alice\n',
  'cram:proof-value\n',
  'pkam:proof-value\n',
  'pol\n',
  'scan\n',
  'lookup:public:publickey@alice\n',
  'info\n',
  'noop\n',
  'enroll:request:{"appName":"wavi"}\n',
];

const List<String> authenticatedTopLevelCommands = [
  'update:public:phone@alice value\n',
  'llookup:phone@alice\n',
  'plookup:public:publickey@alice\n',
  'delete:phone@alice\n',
  'sync:1\n',
  'monitor\n',
  'otp:get\n',
  'batch:lookup:public:publickey@alice\n',
  'stats\n',
  'config:block:add:@mallory\n',
];

const List<String> subcommandsAllowedWithoutAuth = [
  'notify:status:abc123\n',
  'enroll:request:{"appName":"wavi"}\n',
];

const List<String> subcommandsRequiringAuth = [
  'keys:get:public:publickey@alice\n',
  'keys:put:public:publickey@alice\n',
  'keys:unknown:anything\n',
  'enroll:approve:{"enrollmentId":"1"}\n',
  'enroll:deny:{"enrollmentId":"1"}\n',
  'enroll:revoke:{"enrollmentId":"1"}\n',
  'enroll:unrevoke:{"enrollmentId":"1"}\n',
  'enroll:delete:{"enrollmentId":"1"}\n',
  'enroll:list\n',
  'enroll:fetch:1\n',
];

const List<String> representativeListenerCommands = [
  'from:@alice\n',
  'cram:proof-value\n',
  'pkam:proof-value\n',
  'pol\n',
  'scan:showhidden:true:@alice\n',
  'lookup:public:publickey@alice\n',
  'plookup:public:publickey@alice\n',
  'info\n',
  'noop\n',
  'enroll:request:{"appName":"wavi","deviceName":"iphone","namespaces":{"wavi":"rw"},"otp":"<otp>","apkamPublicKey":"<apkamPublicKey>"}\n',
  'update:public:phone@alice +14165551212\n',
  'llookup:phone@alice\n',
  'delete:phone@alice\n',
  'sync:1\n',
  'notify:@bob:phone@alice\n',
  'notify:status:1\n',
  'notify:remove:1\n',
  'notify:update:1\n',
  'monitor\n',
  'otp:get\n',
  'keys:get:public:publickey@alice\n',
  'keys:put:public:publickey@alice:value\n',
  'batch:lookup:public:publickey@alice\n',
  'stats\n',
  'config:block:add:@mallory\n',
];

/// A socket whose every fault can be injected: what it delivers, when, whether
/// it errors, and whether it ends.
///
/// The rest of the outbound tests drive [OutboundMessageListener.messageHandler]
/// directly, which cannot reach `onDone`, `onError`, or anything about timing.
/// These go through `listen()` so the whole path is exercised as the runtime
/// wires it.
class InjectableSocket extends Fake implements Socket {
  final _controller = StreamController<Uint8List>();
  final Completer<void> _doneCompleter = Completer<void>();

  /// Everything the server wrote to this socket, in order.
  final List<String> written = [];

  /// How many times the server destroyed this socket. A count rather than a
  /// flag, so a double-close is visible.
  int destroyCount = 0;
  bool get destroyed => destroyCount > 0;

  void emit(String data) =>
      _controller.add(Uint8List.fromList(utf8.encode(data)));

  void emitBytes(List<int> bytes) =>
      _controller.add(Uint8List.fromList(bytes));

  void emitError(Object error) => _controller.addError(error);

  /// The peer hangs up.
  Future<void> emitDone() => _controller.close();

  @override
  Future get done => _doneCompleter.future;

  @override
  void destroy() {
    destroyCount++;
    // A real Socket.destroy() tears down the read side too, so the close the
    // server performs comes back to it as onDone. Without this the double
    // exercises only half of what the runtime does on every close path.
    if (!_controller.isClosed) _controller.close();
    if (!_doneCompleter.isCompleted) _doneCompleter.complete();
  }

  /// Delivers [data] and destroys in the same turn -- the one production route
  /// to bytes arriving after a close, since already-queued events still
  /// dispatch after the controller is closed.
  void emitThenDestroy(String data) {
    emit(data);
    destroy();
  }

  @override
  void write(Object? obj) => written.add(obj.toString());

  @override
  InternetAddress get remoteAddress => InternetAddress('127.0.0.1');
  @override
  int get remotePort => 9999;
  @override
  InternetAddress get address => InternetAddress('127.0.0.1');
  @override
  int get port => 5555;
  @override
  bool setOption(SocketOption option, bool enabled) => true;

  @override
  StreamSubscription<Uint8List> listen(void Function(Uint8List)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _controller.stream.listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  Future<void> close() async {}
}
