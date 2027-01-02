import 'dart:async';
import 'dart:io';

import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_persistence_secondary_server/dual.dart';
import 'package:at_persistence_secondary_server/hive.dart';
import 'package:at_persistence_secondary_server/sqlite.dart';
import 'package:hive/hive.dart';
import 'package:test/fake.dart';

typedef Store = AtKeyValueStore<String, AtData, AtMetaData?>;

const String key = 'lock.wavi@alice';

AtData record(String value, {int? ttl}) => AtData()
  ..data = value
  ..metaData = (AtMetaData()..ttl = ttl);

/// The keystore of one backend, 'Hive', 'SQLite' or 'Dual', in a temporary
/// directory of its own.
class StoreUnderTest {
  final String backend;
  final Directory _tempDir;
  final AtPersistenceFactory _factory;
  final AtPersistenceBundle _bundle;

  StoreUnderTest._(this.backend, this._tempDir, this._factory, this._bundle);

  /// Opens a new store of [backend] for `@alice`.
  static Future<StoreUnderTest> open(String backend, String prefix) async {
    final tempDir = await Directory.systemTemp.createTemp(prefix);
    final hiveConfig = HivePersistenceConfig.serverDefaults(
      storagePath: '${tempDir.path}/hive',
      commitLogPath: '${tempDir.path}/commitLog',
      accessLogPath: '${tempDir.path}/accessLog',
      notificationStoragePath: '${tempDir.path}/notification',
    );
    final sqliteConfig = SqlitePersistenceConfig.serverDefaults(
        storagePath: '${tempDir.path}/sqlite');
    final AtPersistenceFactory factory;
    final AtPersistenceConfig config;
    switch (backend) {
      case 'Hive':
        factory = HiveAtPersistenceFactory();
        config = hiveConfig;
      case 'SQLite':
        factory = SqliteAtPersistenceFactory();
        config = sqliteConfig;
      default:
        factory = DualWriteAtPersistenceFactory(
            HiveAtPersistenceFactory(), SqliteAtPersistenceFactory());
        config = DualWritePersistenceConfig(
            primary: hiveConfig, secondary: sqliteConfig);
    }
    return StoreUnderTest._(
        backend, tempDir, factory, await factory.initialize('@alice', config));
  }

  Future<void> close() async {
    await _factory.close();
    if (_tempDir.existsSync()) _tempDir.deleteSync(recursive: true);
  }

  Store get ks => _bundle.keyValueStore;

  /// [ks] by name, and for 'Dual' its secondary too.
  Map<String, Store> get stores {
    final b = _bundle;
    return {
      backend: ks,
      if (b is DualWriteBundle) 'Dual secondary': b.secondary.keyValueStore,
    };
  }

  /// The Hive store, which for 'Dual' is the primary.
  HiveAtKeyValueStore get hiveStore {
    final b = _bundle;
    return (b is DualWriteBundle ? b.primary.keyValueStore : ks)
        as HiveAtKeyValueStore;
  }

  /// Puts an [InterposedBox] between [hiveStore] and its box.
  InterposedBox interposeBox() {
    final store = hiveStore;
    final box = InterposedBox(store.getBox() as LazyBox);
    store.hive = _InterposedHive(box);
    return box;
  }

  /// Puts an [InterposedCommitLogBox] between [hiveStore]'s commit log and its
  /// box.
  InterposedCommitLogBox interposeCommitLogBox() {
    final log =
        (hiveStore.commitLog as HiveAtCommitLog).commitLogKeyStore;
    final box = InterposedCommitLogBox(log.getBox() as Box);
    log.hive = _InterposedCommitLogHive(box);
    return box;
  }
}

/// Forwards to a commit log's own box, failing a put on request.
class InterposedCommitLogBox extends Fake implements Box<dynamic> {
  final Box<dynamic> _box;
  Object? nextPutError;

  InterposedCommitLogBox(this._box);

  @override
  bool get isOpen => _box.isOpen;

  @override
  Future<void> put(dynamic key, dynamic value) async {
    final error = nextPutError;
    if (error != null) {
      nextPutError = null;
      throw error;
    }
    await _box.put(key, value);
  }

  @override
  Future<void> delete(dynamic key) => _box.delete(key);

  @override
  Future<void> close() => _box.close();
}

class _InterposedCommitLogHive extends Fake implements HiveInterface {
  final InterposedCommitLogBox _box;

  _InterposedCommitLogHive(this._box);

  @override
  Box<E> box<E>(String name) => _box as Box<E>;
}

/// Holds one box operation from its arrival until [release].
class Hold {
  final Completer<void> _reached = Completer<void>();
  final Completer<void> _released = Completer<void>();

  /// Completes when the held operation has arrived.
  Future<void> get reached => _reached.future;

  void release() => _released.complete();

  Future<void> _arrive() {
    _reached.complete();
    return _released.future;
  }
}

/// Forwards to a store's own box, reporting a queued delete, holding, failing a
/// put or a get on request and recording the box file's length after each
/// change.
class InterposedBox extends Fake implements LazyBox<dynamic> {
  final LazyBox<dynamic> _box;
  void Function()? onDeleteQueued;
  Object? nextPutError;
  Object? nextGetError;
  Hold? _beforePut;
  Hold? _afterPut;
  Hold? _beforeDelete;

  /// The box file's length as each put or delete finished, in call order.
  final List<int?> fileLengthsAfterChanges = [];

  InterposedBox(this._box);

  /// Holds the next put before the box applies it.
  Hold holdNextPut() => _beforePut = Hold();

  /// Holds the next put once the box has applied it.
  Hold holdNextPutOnceApplied() => _afterPut = Hold();

  /// Holds the next delete before the box applies it.
  Hold holdNextDelete() => _beforeDelete = Hold();

  int get fileLength => File(_box.path!).lengthSync();

  Future<void> _recordFileLengthAfter(Future<void> change) {
    final index = fileLengthsAfterChanges.length;
    fileLengthsAfterChanges.add(null);
    change.then((_) => fileLengthsAfterChanges[index] = fileLength).ignore();
    return change;
  }

  @override
  bool get isOpen => _box.isOpen;

  @override
  bool containsKey(dynamic key) => _box.containsKey(key);

  @override
  Future<dynamic> get(dynamic key, {dynamic defaultValue}) async {
    final error = nextGetError;
    if (error != null) {
      nextGetError = null;
      throw error;
    }
    return _box.get(key, defaultValue: defaultValue);
  }

  @override
  Future<void> put(dynamic key, dynamic value) async {
    final error = nextPutError;
    if (error != null) {
      nextPutError = null;
      throw error;
    }
    final before = _beforePut;
    _beforePut = null;
    if (before != null) await before._arrive();
    final after = _afterPut;
    _afterPut = null;
    await _recordFileLengthAfter(_box.put(key, value));
    if (after != null) await after._arrive();
  }

  @override
  Future<void> delete(dynamic key) {
    final before = _beforeDelete;
    if (before == null) return _delete(key);
    _beforeDelete = null;
    return before._arrive().then((_) => _delete(key));
  }

  Future<void> _delete(dynamic key) {
    final deleted = _recordFileLengthAfter(_box.delete(key));
    onDeleteQueued?.call();
    return deleted;
  }

  @override
  Future<void> close() => _box.close();
}

class _InterposedHive extends Fake implements HiveInterface {
  final InterposedBox _box;

  _InterposedHive(this._box);

  @override
  LazyBox<E> lazyBox<E>(String name) => _box as LazyBox<E>;
}
