import 'dart:async';
import 'dart:io';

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
      var pool = FailingRedisConnectionPool();
      await pool.init(AtRedisConfig());
      var held = await pool.getConnection();
      var opening = pool.failure = Completer<void>();

      pool.discardConnection(held);
      var lookups = [for (var i = 0; i < 3; i++) pool.getConnection()];
      var refused = [
        for (var lookup in lookups)
          expectLater(lookup, throwsA(isA<DataStoreException>()))
      ];
      opening.completeError(DataStoreException('Redis connection failed'));
      await Future.wait(refused).timeout(Duration(seconds: 5));

      expect(pool.getSize(), 0);
      pool.failure = null;
      expect(await pool.getConnection(), isNotNull);
    });

    test('when all connections are released, then each is given an error',
        () async {
      var pool = MockRedisConnectionPool(maxPoolSize: 1);
      await pool.init(AtRedisConfig());
      await pool.getConnection();

      var refused = expectLater(
          pool.getConnection(), throwsA(isA<DataStoreException>()));
      pool.releaseAllConnections();
      await refused.timeout(Duration(seconds: 5));

      expect(pool.getSize(), 0);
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

    test('when its command throws too late, then nothing is left unhandled',
        () async {
      var keystore = RedisKeystore(limit: Duration(milliseconds: 100));

      await expectLater(
          keystore.get('alice'), throwsA(isA<DataStoreException>()));
      reply.completeError('stream is closed');
      // An unhandled error fails the test.
      await pumpEventQueue();
    });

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

class FailingRedisConnectionPool extends RedisConnectionPool {
  FailingRedisConnectionPool() : super(maxPoolSize: 1);

  /// While set, a connection fails to open with this future's error.
  Completer<void>? failure;

  @override
  Future<AtRedisConnection> create(AtRedisConfig atRedisConfig) async {
    await failure?.future;
    return AtRedisConnection();
  }
}

class SlowRedisConnectionPool extends RedisConnectionPool {
  SlowRedisConnectionPool() : super(maxPoolSize: 1);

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
