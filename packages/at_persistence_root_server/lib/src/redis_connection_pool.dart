import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';

import 'package:at_persistence_root_server/src/redis_connection.dart';
import 'package:redis/redis.dart';
import 'package:at_persistence_spec/at_persistence_spec.dart';
import 'package:at_utils/at_logger.dart';

class RedisConnectionPool {
  final List<AtRedisConnection> _usedConnections = [];
  final List<AtRedisConnection> _pooledConnections = [];
  final Queue<Completer<AtRedisConnection>> _waiters = Queue();
  int _opening = 0;

  /// The most connections a pool holds when no size is given.
  static const int defaultMaxPoolSize = 15;

  /// The time a lookup has for all its Redis work, and the time opening a
  /// connection has.
  static const Duration lookupLimit = Duration(seconds: 5);

  final int _initialPoolSize = 5;
  final int _maxPoolSize;
  AtRedisConfig? _atRedisConfig;
  final logger = AtSignLogger('RedisConnectionPool');

  /// A pool that holds at most [maxPoolSize] connections, which is at least 1.
  RedisConnectionPool({int maxPoolSize = defaultMaxPoolSize})
      : _maxPoolSize = maxPoolSize {
    if (maxPoolSize < 1) {
      throw ArgumentError.value(maxPoolSize, 'maxPoolSize', 'must be at least 1');
    }
  }

  Future<bool> init(AtRedisConfig? atRedisConfig) async {
    _atRedisConfig = atRedisConfig;
    logger.info('initializing redis connection pool');
    for (var i = 0; i < min(_initialPoolSize, _maxPoolSize); i++) {
      var conn = await create(atRedisConfig!);
      _pooledConnections.add(conn);
    }
    logger.info('completed init redis connection pool');
    return true;
  }

  /// A connection for the caller's use, waiting in arrival order for one to
  /// come free or be opened; throws [DataStoreException] after [within], or
  /// the error of the open it was waiting on.
  Future<AtRedisConnection> getConnection(
      {Duration within = lookupLimit}) async {
    if (_pooledConnections.isNotEmpty) {
      var connection = _pooledConnections.removeLast();
      _usedConnections.add(connection);
      return connection;
    }
    var waiter = Completer<AtRedisConnection>();
    _waiters.add(waiter);
    _openForWaiters();
    return waiter.future.timeout(within, onTimeout: () {
      _waiters.remove(waiter);
      throw DataStoreException(
          'No Redis connection within ${within.inMilliseconds} ms');
    });
  }

  void releaseConnection(AtRedisConnection connection) {
    if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete(connection);
      return;
    }
    _pooledConnections.add(connection);
    _usedConnections.remove(connection);
  }

  /// Closes a failed connection taken from the pool, and the idle ones.
  void discardConnection(AtRedisConnection connection) {
    _usedConnections.remove(connection);
    final failed = [connection, ..._pooledConnections];
    _pooledConnections.clear();
    for (final c in failed) {
      c.close();
    }
    _openForWaiters();
  }

  void _openForWaiters() {
    while (_opening < _waiters.length &&
        getSize() + _opening < _maxPoolSize) {
      _open();
    }
  }

  /// Opens a connection for whichever caller is first in line when it opens.
  Future<void> _open() async {
    _opening++;
    try {
      final AtRedisConnection connection;
      try {
        connection = await create(_atRedisConfig!);
      } finally {
        _opening--;
      }
      _usedConnections.add(connection);
      releaseConnection(connection);
    } catch (e, trace) {
      if (_waiters.isNotEmpty) {
        _waiters.removeFirst().completeError(e, trace);
      } else {
        logger.warning('Could not open a redis connection: $e');
      }
      _openForWaiters();
    }
  }

  Future<AtRedisConnection> create(AtRedisConfig atRedisConfig) async {
    var atRedisConnection = AtRedisConnection();
    var connection = RedisConnection();
    try {
      final spent = Stopwatch()..start();
      final opened = Completer<Command>();
      // NOTE the socket and the redis client raise errors outside any call,
      // which end the process unless the zone they started in catches them.
      runZonedGuarded(() async {
        try {
          // NOTE the socket is opened here so that it can be destroyed.
          final socket = await Socket.connect(
              atRedisConfig.host, atRedisConfig.port!,
              timeout: lookupLimit);
          atRedisConnection.socket = socket;
          opened.complete(await connection.connectWithSocket(socket));
        } catch (e, trace) {
          opened.completeError(e, trace);
        }
      }, (e, _) => logger.warning('Error on a Redis connection: $e'));
      final command = await opened.future;
      // NOTE sent from outside the zone, as an error cannot cross into or out
      // of it and must reach this await.
      if (atRedisConfig.auth != null) {
        final authorised =
            command.send_object(['AUTH', '${atRedisConfig.auth}']);
        await authorised.timeout(lookupLimit - spent.elapsed);
      }
      atRedisConnection.command = command;
    } catch (e) {
      atRedisConnection.close();
      if (e is SocketException) {
        logger.severe('SocketException connecting to redis: ${e.message}');
        throw DataStoreException('Redis connection failed',
            vendorErrorCode: e.osError!.errorCode, vendorException: e);
      } else if (e is RedisError) {
        logger.severe('Error connecting to redis: ${e.toString()}');
        throw DataStoreException(e.toString());
      }
      throw DataStoreException('Redis connection failed');
    }
    return atRedisConnection;
  }

  int getSize() => _usedConnections.length + _pooledConnections.length;

  int getUsedSize() => _usedConnections.length;

  int getPooledSize() => _pooledConnections.length;

  void releaseAllConnections() async {
    final connections = [..._usedConnections, ..._pooledConnections];
    _usedConnections.clear();
    _pooledConnections.clear();
    for (final c in connections) {
      await c.close();
    }
  }
}
