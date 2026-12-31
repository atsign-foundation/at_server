import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:at_persistence_root_server/at_persistence_root_server.dart';
import 'package:at_persistence_root_server/src/redis_connection.dart';
import 'package:at_persistence_root_server/src/redis_connection_pool.dart';
import 'package:at_persistence_spec/at_persistence_spec.dart';
import 'package:redis/redis.dart';
import 'package:test/test.dart';

void main() {
  group('Connection pool test', () {
    test('connection pool default pool size', () async {
      var config = AtRedisConfig();
      var mockConnPool = MockRedisConnectionPool();
      await mockConnPool.init(config);
      expect(mockConnPool.getPooledSize(), 5);
    });

    test('connection pool default used size', () async {
      var config = AtRedisConfig();
      var mockConnPool = MockRedisConnectionPool();
      await mockConnPool.init(config);
      expect(mockConnPool.getUsedSize(), 0);
    });

    test('connection pool test total size', () async {
      var config = AtRedisConfig();
      var mockConnPool = MockRedisConnectionPool();
      await mockConnPool.init(config);
      await mockConnPool.getConnection();
      await mockConnPool.getConnection();
      expect(mockConnPool.getSize(), 5);
    });

    test('connection pool test connection', () async {
      var config = AtRedisConfig();
      var mockConnPool = MockRedisConnectionPool();
      await mockConnPool.init(config);
      var atRedisConnection = await mockConnPool.getConnection();
      expect(atRedisConnection, isNotNull);
    });

    test('connection pool test used size', () async {
      var config = AtRedisConfig();
      var mockConnPool = MockRedisConnectionPool();
      await mockConnPool.init(config);
      await mockConnPool.getConnection();
      await mockConnPool.getConnection();
      expect(mockConnPool.getUsedSize(), 2);
      expect(mockConnPool.getPooledSize(), 3);
    });

    test('connection pool test release connection', () async {
      var config = AtRedisConfig();
      var mockConnPool = MockRedisConnectionPool();
      await mockConnPool.init(config);
      await mockConnPool.getConnection();
      var atRedisConnection_2 = await mockConnPool.getConnection();
      mockConnPool.releaseConnection(atRedisConnection_2);
      expect(mockConnPool.getUsedSize(), 1);
      expect(mockConnPool.getPooledSize(), 4);
    });

    test('connection pool test additional connections', () async {
      var config = AtRedisConfig();
      var mockConnPool = MockRedisConnectionPool();
      await mockConnPool.init(config);
      await mockConnPool.getConnection();
      await mockConnPool.getConnection();
      await mockConnPool.getConnection();
      await mockConnPool.getConnection();
      await mockConnPool.getConnection();
      var atRedisConnection_6 = await mockConnPool.getConnection();
      expect(atRedisConnection_6, isNotNull);
      expect(mockConnPool.getPooledSize(), 0);
      expect(mockConnPool.getUsedSize(), 6);
    });
  });

  group('Given a pool with no size set', () {
    test('when 15 connections are in use, then a 16th waits for one', () async {
      var pool = MockRedisConnectionPool();
      await pool.init(AtRedisConfig());
      var connections = <AtRedisConnection>[];
      for (var i = 0; i < 15; i++) {
        connections.add(await pool.getConnection());
      }
      expect(pool.getUsedSize(), 15);
      await expectWaitsForRelease(pool, connections.first);
    });
  });

  group('Given a pool of at most 30 connections', () {
    test('when 30 are in use, then each has its own and a 31st waits for one',
        () async {
      var pool = MockRedisConnectionPool(maxPoolSize: 30);
      await pool.init(AtRedisConfig());
      var connections = <AtRedisConnection>{};
      for (var i = 0; i < 30; i++) {
        connections.add(await pool.getConnection());
      }
      expect(connections, hasLength(30));
      await expectWaitsForRelease(pool, connections.first);
    });
  });

  test('Given a most of 0, when a pool is made, then it is refused', () {
    expect(() => MockRedisConnectionPool(maxPoolSize: 0), throwsArgumentError);
  });

  group('Given a pool of at most 2 connections', () {
    test('when it starts, then it holds 2', () async {
      var pool = MockRedisConnectionPool(maxPoolSize: 2);
      await pool.init(AtRedisConfig());
      expect(pool.getSize(), 2);
    });
  });

  group('Given lookups waiting for a connection', () {
    test('when none can be opened, then each of them is given the error',
        () async {
      var pool = SlowRedisConnectionPool();
      await pool.init(AtRedisConfig());
      var held = await pool.getConnection();
      var opening = pool.opening = Completer<void>();

      pool.discardConnection(held);
      var lookups = [for (var i = 0; i < 3; i++) pool.getConnection()];
      var openError = isA<DataStoreException>()
          .having((e) => e.message, 'message', 'Redis connection failed');
      var refused = [
        for (var lookup in lookups) expectLater(lookup, throwsA(openError))
      ];
      opening.completeError(DataStoreException('Redis connection failed'));
      await Future.wait(refused).timeout(Duration(seconds: 1));

      expect(pool.getSize(), 0);
      pool.opening = null;
      expect(await pool.getConnection(), isNotNull);
    });
  });

  group('Given a caller that has run out of time', () {
    const short = Duration(milliseconds: 100);
    final timedOut = throwsA(isA<DataStoreException>());

    test('when it was waiting, then it is not handed a connection later',
        () async {
      var pool = MockRedisConnectionPool(maxPoolSize: 1);
      await pool.init(AtRedisConfig());
      var held = await pool.getConnection();

      await expectLater(pool.getConnection(within: short), timedOut);
      pool.releaseConnection(held);

      expect(pool.getUsedSize(), 0);
      expect(pool.getPooledSize(), 1);
    });

    test('when its connection opens afterwards, then the pool keeps it',
        () async {
      var pool = SlowRedisConnectionPool();
      await pool.init(AtRedisConfig());
      pool.discardConnection(await pool.getConnection());
      var opening = pool.opening = Completer<void>();

      await expectLater(pool.getConnection(within: short), timedOut);
      opening.complete();
      await pumpEventQueue();

      expect(pool.getPooledSize(), 1);
      expect(pool.getUsedSize(), 0);
    });

    test('when its connection fails to open afterwards, then its place is free',
        () async {
      var pool = SlowRedisConnectionPool();
      await pool.init(AtRedisConfig());
      pool.discardConnection(await pool.getConnection());
      var opening = pool.opening = Completer<void>();

      await expectLater(pool.getConnection(within: short), timedOut);
      opening.completeError(DataStoreException('Redis connection failed'));
      await pumpEventQueue();

      pool.opening = null;
      expect(await pool.getConnection(within: short), isNotNull);
    });
  });

  group('Given a lookup through a pool of 1 connection', () {
    late SlowRedisConnectionPool pool;
    late Completer<String> reply;

    setUp(() async {
      reply = Completer<String>();
      pool = SlowRedisConnectionPool()..reply = reply.future;
      await pool.init(AtRedisConfig());
      RedisConnectionManager.getInstance().pool = pool;
    });

    tearDown(() => RedisConnectionManager.getInstance().pool = null);

    test('when it has waited, then the command has only the time left',
        () async {
      var keystore = RedisKeystore(limit: Duration(seconds: 1));
      var held = await pool.getConnection();
      var taken = Stopwatch()..start();
      Timer(Duration(milliseconds: 600), () => pool.releaseConnection(held));

      await expectLater(
          keystore.get('alice'), throwsA(isA<DataStoreException>()));

      expect(taken.elapsed, lessThan(Duration(milliseconds: 1400)));
    });

    test('when none comes free, then it is failed at its limit', () async {
      var keystore = RedisKeystore(limit: Duration(milliseconds: 500));
      await pool.getConnection();

      await expectLater(keystore.get('alice').timeout(Duration(seconds: 3)),
          throwsA(isA<DataStoreException>()));
    });

    test(
        'when one comes free just before it stops waiting, '
        'then its command completes and the connection is kept', () async {
      var keystore = RedisKeystore(limit: Duration(seconds: 2));
      var held = await pool.getConnection();
      Timer(Duration(milliseconds: 1400), () {
        pool.releaseConnection(held);
        Timer(Duration(milliseconds: 300), () => reply.complete('value'));
      });

      expect(await keystore.get('alice'), 'value');

      expect(pool.getPooledSize(), 1);
    });

    test(
        'when one comes free only in the time kept for the command, '
        'then it is failed and the connection is kept', () async {
      var keystore = RedisKeystore(limit: Duration(seconds: 2));
      var held = await pool.getConnection();
      var released = Completer<void>();
      Timer(Duration(milliseconds: 1800), () {
        pool.releaseConnection(held);
        released.complete();
      });

      await expectLater(
          keystore.get('alice'), throwsA(isA<DataStoreException>()));
      await released.future;
      await pumpEventQueue();

      expect(pool.getPooledSize(), 1);
    });
  });

  test(
      'Given a Redis that answers nothing and closes nothing, when lookups '
      'run out of time, then their sockets are closed', () async {
    var redis = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(redis.close);
    var accepted = <Socket>[];
    var closedByClient = <Socket>{};
    redis.listen((socket) {
      accepted.add(socket);
      // NOTE this server never closes its side.
      socket.listen((_) {}, onError: (_) {});
      socket.done.then<void>((_) {}, onError: (_) {
        closedByClient.add(socket);
      });
    });
    var pool = RedisConnectionPool(maxPoolSize: 2);
    await pool.init(AtRedisConfig()
      ..host = redis.address.address
      ..port = redis.port);
    RedisConnectionManager.getInstance().pool = pool;
    addTearDown(() => RedisConnectionManager.getInstance().pool = null);
    var keystore = RedisKeystore(limit: Duration(milliseconds: 500));

    for (var round = 1; round <= 3; round++) {
      await Future.wait([
        for (var i = 0; i < 2; i++)
          expectLater(
              keystore.get('alice'), throwsA(isA<DataStoreException>()))
      ]);
      // A write lands on a socket the client has only shut for writing, and
      // fails on one it has closed.
      final waited = Stopwatch()..start();
      while (closedByClient.length < 2 * round &&
          waited.elapsed < Duration(seconds: 10)) {
        for (var socket in accepted) {
          if (!closedByClient.contains(socket)) socket.add([0]);
        }
        await Future.delayed(Duration(milliseconds: 50));
      }
      expect(accepted, hasLength(2 * round));
      expect(closedByClient, hasLength(2 * round));
    }
  });

  test(
      'Given a Redis that never completes a connect, when a connection is '
      'opened, then it fails within the limit', () async {
    // A listener that accepts nothing leaves a connect unanswered once its
    // backlog is full.
    var redis = await RawServerSocket.bind(InternetAddress.loopbackIPv4, 0,
        backlog: 1);
    addTearDown(redis.close);
    var queued = <Socket>[];
    addTearDown(() {
      for (var socket in queued) {
        socket.destroy();
      }
    });
    var full = false;
    while (!full && queued.length < 16) {
      try {
        queued.add(await Socket.connect(redis.address, redis.port,
            timeout: Duration(seconds: 1)));
      } on SocketException {
        full = true;
      }
    }
    expect(full, isTrue, reason: 'the backlog did not fill');
    var config = AtRedisConfig()
      ..host = redis.address.address
      ..port = redis.port;

    await expectLater(
        RedisConnectionPool().create(config).timeout(Duration(seconds: 6)),
        throwsA(isA<DataStoreException>()));
  });

  test(
      'Given a Redis that never answers AUTH, when a connection is opened, '
      'then it fails and its socket is closed', () async {
    var redis = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(redis.close);
    var closed = Completer<void>();
    redis.listen((socket) => socket.listen((_) {},
        onDone: () {
          socket.destroy();
          closed.complete();
        }));
    var config = AtRedisConfig()
      ..host = redis.address.address
      ..port = redis.port
      ..auth = 'secret';

    await expectLater(RedisConnectionPool().create(config),
        throwsA(isA<DataStoreException>()));
    await closed.future.timeout(Duration(seconds: 1));
  });

  group('Given a Redis that resets its connections', () {
    tearDown(() => RedisConnectionManager.getInstance().pool = null);

    test(
        'when a lookup is in flight and other connections are idle, '
        'then no error is left uncaught and a new connection serves the next',
        () async {
      var uncaught = await uncaughtDuring(() async {
        var redis = await ResettingRedis.start();
        addTearDown(redis.server.close);
        var pool = await redis.pool(maxPoolSize: 5);
        var keystore = RedisKeystore(limit: Duration(seconds: 2));
        redis.answering = false;
        var taken = Stopwatch()..start();
        var failed = expectLater(
            keystore.get('alice'), throwsA(isA<SocketException>()));
        // The client sees the reset of the connection in use first.
        var inUse = await redis.askedOn.future;
        for (var socket in [inUse, ...redis.sockets.toSet()..remove(inUse)]) {
          redis.reset(socket);
        }
        await failed;
        expect(taken.elapsed, lessThan(Duration(seconds: 1)));
        await Future.delayed(Duration(milliseconds: 200));
        expect(pool.getSize(), 0);

        redis.answering = true;
        expect(await keystore.get('bob'), 'value');
        expect(redis.sockets, hasLength(6));
      });

      expect(uncaught, isEmpty);
    });

    test(
        'when a command is sent before the reset is seen, '
        'then no error is left uncaught and the lookup fails at its limit',
        () async {
      var uncaught = await uncaughtDuring(() async {
        var redis = await ResettingRedis.start();
        addTearDown(redis.server.close);
        var pool = await redis.pool(maxPoolSize: 1);
        var keystore = RedisKeystore(limit: Duration(seconds: 1));
        redis.reset(redis.sockets.single);
        // NOTE blocking leaves the reset unseen until the command is sent.
        sleep(Duration(milliseconds: 100));

        await expectLater(keystore.get('alice').timeout(Duration(seconds: 3)),
            throwsA(isA<DataStoreException>()));
        expect(pool.getSize(), 0);

        expect(await keystore.get('bob'), 'value');
        expect(redis.sockets, hasLength(2));
      });

      expect(uncaught, isEmpty);
    });
  }, testOn: 'linux || mac-os');

  group('Given a Redis that answers a lookup with an error', () {
    const loading = 'LOADING Redis is loading the dataset in memory';
    final errorReply = throwsA(
        isA<RedisError>().having((e) => e.error, 'error', equals(loading)));

    tearDown(() => RedisConnectionManager.getInstance().pool = null);

    test('when the lookup fails, then no connection is closed', () async {
      var pool = SlowRedisConnectionPool(maxPoolSize: 3)
        ..reply = (Future<String>.error(RedisError(loading))..ignore());
      await pool.init(AtRedisConfig());
      RedisConnectionManager.getInstance().pool = pool;

      await expectLater(RedisKeystore().get('alice'), errorReply);

      expect(pool.getPooledSize(), 3);
      expect(pool.getUsedSize(), 0);
    });

    test('when the next lookup arrives, then the same connection serves it',
        () async {
      var redis = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(redis.close);
      var accepted = <Socket>[];
      redis.listen((socket) {
        accepted.add(socket);
        socket.listen((data) {
          var command = String.fromCharCodes(data).trim().split('\r\n');
          var key = command.last;
          if (command.contains('AUTH')) {
            socket.write('+OK\r\n');
          } else if (key == 'loading') {
            socket.write('-$loading\r\n');
          } else {
            socket.write('\$${key.length}\r\n$key\r\n');
          }
        });
      });
      var pool = RedisConnectionPool(maxPoolSize: 1);
      await pool.init(AtRedisConfig()
        ..host = redis.address.address
        ..port = redis.port
        ..auth = 'secret');
      RedisConnectionManager.getInstance().pool = pool;
      var keystore = RedisKeystore();

      await expectLater(keystore.get('loading'), errorReply);

      expect(await keystore.get('alice'), 'alice');
      expect(await keystore.get('bob'), 'bob');
      expect(accepted, hasLength(1));
    });
  });
}

/// The errors nothing handles while [body] runs.
Future<List<Object>> uncaughtDuring(Future<void> Function() body) async {
  var uncaught = <Object>[];
  var ran = Completer<void>();
  runZonedGuarded(() async {
    try {
      await body();
      ran.complete();
    } catch (e, trace) {
      ran.completeError(e, trace);
    }
  }, (e, _) => uncaught.add(e));
  await ran.future;
  return uncaught;
}

/// A Redis on loopback which can reset its connections.
class ResettingRedis {
  final ServerSocket server;
  final List<Socket> sockets = [];
  bool answering = true;

  /// The connection a GET arrived on while not answering.
  final askedOn = Completer<Socket>();

  ResettingRedis(this.server) {
    server.listen((socket) {
      sockets.add(socket);
      socket.listen((data) {
        var command = String.fromCharCodes(data);
        if (answering) {
          socket.write(
              command.contains('AUTH') ? '+OK\r\n' : '\$5\r\nvalue\r\n');
        } else if (!askedOn.isCompleted && command.contains('GET')) {
          askedOn.complete(socket);
        }
      }, onError: (_) {});
    });
  }

  static Future<ResettingRedis> start() async => ResettingRedis(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));

  /// A pool of connections to this Redis, set as the one lookups use.
  Future<RedisConnectionPool> pool({required int maxPoolSize}) async {
    var pool = RedisConnectionPool(maxPoolSize: maxPoolSize);
    await pool.init(AtRedisConfig()
      ..host = server.address.address
      ..port = server.port
      ..auth = 'secret');
    RedisConnectionManager.getInstance().pool = pool;
    return pool;
  }

  void reset(Socket socket) {
    // SO_LINGER on with no time, so that closing sends a reset.
    var mac = Platform.isMacOS;
    socket.setRawOption(RawSocketOption(mac ? 0xffff : 1, mac ? 0x80 : 13,
        Uint8List.fromList([1, 0, 0, 0, 0, 0, 0, 0])));
    socket.destroy();
  }
}

/// Expects a further caller of [pool] to be given [released] only once it is.
Future<void> expectWaitsForRelease(
    RedisConnectionPool pool, AtRedisConnection released) async {
  var size = pool.getSize();
  AtRedisConnection? given;
  var waiting = pool.getConnection().then((c) => given = c);
  await pumpEventQueue();
  expect(given, isNull);
  expect(pool.getSize(), size);
  pool.releaseConnection(released);
  expect(await waiting, same(released));
}

class SlowRedisConnectionPool extends RedisConnectionPool {
  SlowRedisConnectionPool({int maxPoolSize = 1})
      : super(maxPoolSize: maxPoolSize);

  /// While set, a connection is not opened until this completes.
  Completer<void>? opening;

  /// What every GET on a connection of this pool returns.
  Future<String>? reply;

  @override
  Future<AtRedisConnection> create(AtRedisConfig atRedisConfig) async {
    await opening?.future;
    return AtRedisConnection()..command = FixedCommand(this);
  }
}

class FixedCommand extends Command {
  final SlowRedisConnectionPool pool;

  FixedCommand(this.pool) : super(null);

  @override
  Future get(String key) => pool.reply!;
}

class MockRedisConnectionPool extends RedisConnectionPool {
  MockRedisConnectionPool(
      {int maxPoolSize = RedisConnectionPool.defaultMaxPoolSize})
      : super(maxPoolSize: maxPoolSize);

  @override
  Future<AtRedisConnection> create(AtRedisConfig atRedisConfig) async {
    return AtRedisConnection();
  }
}

//class MockRedisConnectionPool extends Mock implements RedisConnectionPool {
//
//}
