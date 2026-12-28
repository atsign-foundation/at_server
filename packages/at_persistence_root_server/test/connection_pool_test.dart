import 'package:at_persistence_root_server/src/redis_connection.dart';
import 'package:at_persistence_root_server/src/redis_connection_pool.dart';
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
    test('when 15 connections are in use, then a 16th is refused', () async {
      var pool = MockRedisConnectionPool();
      await pool.init(AtRedisConfig());
      for (var i = 0; i < 15; i++) {
        await pool.getConnection();
      }
      expect(pool.getUsedSize(), 15);
      await expectLater(pool.getConnection(), throwsException);
    });
  });

  group('Given a pool of at most 30 connections', () {
    test('when 30 are in use, then each has its own and a 31st is refused',
        () async {
      var pool = MockRedisConnectionPool(maxPoolSize: 30);
      await pool.init(AtRedisConfig());
      var connections = <AtRedisConnection>{};
      for (var i = 0; i < 30; i++) {
        connections.add(await pool.getConnection());
      }
      expect(connections, hasLength(30));
      await expectLater(pool.getConnection(), throwsException);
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
