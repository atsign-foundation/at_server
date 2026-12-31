import 'dart:async';
import 'dart:math';

import 'package:at_persistence_root_server/at_persistence_root_server.dart';
import 'package:at_persistence_root_server/src/redis_connection.dart';
import 'package:at_persistence_root_server/src/redis_connection_pool.dart';
import 'package:at_persistence_spec/at_persistence_spec.dart';
import 'package:redis/redis.dart';
import 'package:test/test.dart';

/// Catalogue: features/directory/redis_connections.feature
void main() {
  final keystore = RedisKeystore();
  const patience = Duration(seconds: 5);

  Future<FakePool> directoryPool(int most) async {
    final pool = FakePool(most);
    await pool.init(AtRedisConfig());
    RedisConnectionManager.getInstance().pool = pool;
    return pool;
  }

  tearDown(() => RedisConnectionManager.getInstance().pool = null);

  test('The most holds when lookups arrive together', () async {
    final pool = await directoryPool(15);
    // The connections opened at the start are busy, so none is free.
    final busy = [for (var i = 0; i < 5; i++) await pool.getConnection()];
    pool.opening = Completer<void>();
    final asked = <String>[];
    final replies = <Completer<String>>[];
    pool.answer = (_, key) {
      asked.add(key);
      replies.add(Completer<String>());
      return replies.last.future;
    };
    final keys = [for (var i = 0; i < 40; i++) 'atsign$i'];

    final lookups = Future.wait([for (final key in keys) keystore.get(key)]);
    lookups.ignore();
    await pumpEventQueue();
    pool.opening.complete();
    await pumpEventQueue();

    expect(pool.mostOpen, 15);
    expect(asked, hasLength(10));

    for (var i = 0; i < keys.length; i++) {
      expect(replies.length, greaterThan(i));
      replies[i].complete('${asked[i]}.example:6464');
      await pumpEventQueue();
    }
    expect(await lookups.timeout(patience),
        [for (final key in keys) '$key.example:6464']);
    expect(asked, keys);
    expect(pool.mostOpen, 15);

    busy.forEach(pool.releaseConnection);
    expect(pool.getSize(), 15);
    expect(pool.getUsedSize(), 0);
  });

  test('A lookup whose Redis command fails does not use up a connection',
      () async {
    final pool = await directoryPool(15);
    final failure = StateError('StreamSink is closed');
    pool.answer = (_, key) => key.startsWith('failing')
        ? Future.error(failure)
        : Future.value('alice.example:6464');

    for (var i = 0; i < 15; i++) {
      await expectLater(keystore.get('failing$i'), throwsA(same(failure)));
    }

    expect(await keystore.get('alice').timeout(patience), 'alice.example:6464');
    expect(pool.getUsedSize(), 0);
    expect(pool.mostOpen, lessThanOrEqualTo(15));
  });

  test('A connection whose command failed is not used again', () async {
    final pool = await directoryPool(1);
    final failure = StateError('StreamSink is closed');
    final reply = Completer<String>();
    final servedOn = <AtRedisConnection>[];
    pool.answer = (connection, key) {
      servedOn.add(connection);
      return key == 'failing' ? reply.future : Future.value('$key.example');
    };

    final failing = keystore.get('failing');
    await pumpEventQueue();
    final next = keystore.get('alice');
    next.ignore();
    reply.completeError(failure);
    await expectLater(failing, throwsA(same(failure)));

    final failed = servedOn.first as FakeConnection;
    expect(failed.closed, isTrue);
    expect(await next.timeout(patience), 'alice.example');
    expect(await keystore.get('bob').timeout(patience), 'bob.example');
    expect(servedOn.skip(1), everyElement(isNot(same(failed))));
    expect(pool.opened, hasLength(2));
  });

  test('A lookup that cannot be served in 5 seconds is failed', () async {
    final pool = await directoryPool(15);
    final reply = Completer<String>();
    final servedOn = <AtRedisConnection>[];
    pool.answer = (connection, key) {
      servedOn.add(connection);
      return key == 'alice' ? reply.future : Future.value('$key.example');
    };

    final taken = Stopwatch()..start();
    await expectLater(keystore.get('alice').timeout(Duration(seconds: 8)),
        throwsA(isA<DataStoreException>()));
    expect(taken.elapsed, greaterThan(Duration(milliseconds: 4900)));

    final held = servedOn.single as FakeConnection;
    expect(held.closed, isTrue);
    // The abandoned command's late error is consumed.
    reply.completeError('stream is closed');
    expect(await keystore.get('bob').timeout(patience), 'bob.example');
    expect(servedOn.last, isNot(same(held)));
  });

  test('When one connection fails, the idle ones go with it', () async {
    final pool = await directoryPool(15);
    final beforeRestart = [...pool.opened];
    final servedOn = <AtRedisConnection>[];
    pool.answer = (connection, key) {
      servedOn.add(connection);
      return beforeRestart.contains(connection)
          ? Future.error(StateError('StreamSink is closed'))
          : Future.value('$key.example');
    };
    expect(beforeRestart, hasLength(5));

    await expectLater(keystore.get('alice'), throwsStateError);

    expect(beforeRestart.map((c) => c.closed), everyElement(isTrue));
    expect(await keystore.get('bob').timeout(patience), 'bob.example');
    expect(beforeRestart, isNot(contains(servedOn.last)));
    expect(pool.getSize(), 1);
  });

  test('An error reply from Redis keeps the connection', () async {
    final pool = await directoryPool(15);
    final held = [...pool.opened];
    final servedOn = <AtRedisConnection>[];
    pool.answer = (connection, key) {
      servedOn.add(connection);
      return key == 'alice'
          ? Future.error(RedisError('LOADING Redis is loading the dataset'))
          : Future.value('$key.example');
    };

    await expectLater(
        keystore.get('alice'),
        throwsA(isA<RedisError>()
            .having((e) => e.error, 'error', startsWith('LOADING'))));

    expect(held.map((c) => c.closed), everyElement(isFalse));
    expect(await keystore.get('bob').timeout(patience), 'bob.example');
    expect(held, contains(servedOn.last));
    expect(pool.opened, hasLength(held.length));
  });
}

class FakePool extends RedisConnectionPool {
  FakePool(int most) : super(maxPoolSize: most);

  /// Every connection is opened when this completes.
  Completer<void> opening = Completer<void>()..complete();

  /// What Redis replies to a GET of a key sent on a connection.
  Future<String> Function(AtRedisConnection connection, String key) answer =
      (_, key) async => key;

  final List<FakeConnection> opened = [];

  /// The most connections open or being opened at once.
  int mostOpen = 0;
  int _beingOpened = 0;

  @override
  Future<AtRedisConnection> create(AtRedisConfig atRedisConfig) async {
    _beingOpened++;
    mostOpen =
        max(mostOpen, _beingOpened + opened.where((c) => !c.closed).length);
    await opening.future;
    _beingOpened--;
    final connection = FakeConnection();
    connection.command = FakeCommand(this, connection);
    opened.add(connection);
    return connection;
  }
}

class FakeConnection extends AtRedisConnection {
  bool closed = false;

  @override
  Future<void> close() async => closed = true;
}

class FakeCommand extends Command {
  final FakePool pool;
  final FakeConnection sentOn;

  FakeCommand(this.pool, this.sentOn) : super(null);

  @override
  Future get(String key) => pool.answer(sentOn, key);
}
