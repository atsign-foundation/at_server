import 'dart:async';

import 'package:at_persistence_root_server/src/redis_connection_manager.dart';
import 'package:at_persistence_root_server/src/redis_connection_pool.dart';
import 'package:at_persistence_spec/at_persistence_spec.dart';
import 'package:at_utils/at_logger.dart';

class RedisKeystore implements Keystore<String, String?> {
  final logger = AtSignLogger('RedisKeystore');
  final Duration _limit;

  /// A keystore whose lookups each have [limit] for all their Redis work.
  RedisKeystore({Duration limit = RedisConnectionPool.lookupLimit})
      : _limit = limit;

  @override
  Future<String?> get(String key) async {
    final spent = Stopwatch()..start();
    var atRedisConnection = await RedisConnectionManager.getInstance()
        .getConnection(within: _limit);
    String? result;
    try {
      result = await atRedisConnection.command
          .get(key)
          .timeout(_limit - spent.elapsed);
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
