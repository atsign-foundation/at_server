import 'dart:async';

import 'package:at_persistence_root_server/src/redis_connection_manager.dart';
import 'package:at_persistence_root_server/src/redis_connection_pool.dart';
import 'package:at_persistence_spec/at_persistence_spec.dart';
import 'package:at_utils/at_logger.dart';
import 'package:redis/redis.dart' show RedisError;

class RedisKeystore implements Keystore<String, String?> {
  final logger = AtSignLogger('RedisKeystore');
  final Duration _limit;

  /// A keystore whose lookups each have [limit] for all their Redis work.
  RedisKeystore({Duration limit = RedisConnectionPool.lookupLimit})
      : _limit = limit;

  @override
  Future<String?> get(String key) async {
    final spent = Stopwatch()..start();
    // NOTE a fifth of the limit is kept for the command, so that a connection
    // which comes free late is not closed for the command's want of time.
    var atRedisConnection = await RedisConnectionManager.getInstance()
        .getConnection(within: _limit - _limit ~/ 5);
    String? result;
    try {
      result = await atRedisConnection.command
          .get(key)
          .timeout(_limit - spent.elapsed);
    } on RedisError {
      // NOTE an error reply is an answer, so the connection is still good.
      RedisConnectionManager.getInstance().releaseConnection(atRedisConnection);
      rethrow;
    } catch (e) {
      RedisConnectionManager.getInstance().discardConnection(atRedisConnection);
      if (e is TimeoutException) {
        throw DataStoreException(
            'No answer from Redis within ${_limit.inMilliseconds} ms');
      }
      rethrow;
    }
    logger.finer('redis key $key result $result');
    RedisConnectionManager.getInstance().releaseConnection(atRedisConnection);
    return result;
  }
}
