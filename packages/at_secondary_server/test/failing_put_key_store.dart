import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';

class FailingPutKeyStore
    implements AtKeyValueStore<String, AtData, AtMetaData?> {
  FailingPutKeyStore(this._inner);

  final AtKeyValueStore<String, AtData, AtMetaData?> _inner;

  final Set<String> failingPuts = <String>{};

  @override
  AtCommitLog? get commitLog => _inner.commitLog;

  @override
  set commitLog(AtCommitLog? log) => _inner.commitLog = log;

  @override
  List<Future<void> Function(String key, {required bool skipCommit})>
      get preRemoveHooks => _inner.preRemoveHooks;

  @override
  List<Future<void> Function(String key, {required bool skipCommit})>
      get postRemoveHooks => _inner.postRemoveHooks;

  @override
  Stream<KeyStoreChange> get changes => _inner.changes;

  @override
  bool get supportsSnapshots => _inner.supportsSnapshots;

  @override
  bool get supportsPathQueries => _inner.supportsPathQueries;

  @override
  Future<void> initialize() => _inner.initialize();

  @override
  Future<AtData?> get(String key) => _inner.get(key);

  @override
  Future<int?> put(String key, AtData value,
      {bool skipCommit = false,
      AtAssertedTimestamps? assertedTimestamps}) async {
    _refuse(key);
    return _inner.put(key, value,
        skipCommit: skipCommit, assertedTimestamps: assertedTimestamps);
  }

  @override
  Future<int?> create(String key, AtData value,
      {bool skipCommit = false,
      AtAssertedTimestamps? assertedTimestamps}) async {
    _refuse(key);
    return _inner.create(key, value,
        skipCommit: skipCommit, assertedTimestamps: assertedTimestamps);
  }

  @override
  Future<int?> remove(String key,
          {bool skipCommit = false, DateTime? deletedAt}) =>
      _inner.remove(key, skipCommit: skipCommit, deletedAt: deletedAt);

  @override
  Future<int?> putMeta(String key, AtMetaData? metadata,
      {bool skipCommit = false,
      AtAssertedTimestamps? assertedTimestamps}) async {
    _refuse(key);
    return _inner.putMeta(key, metadata,
        skipCommit: skipCommit, assertedTimestamps: assertedTimestamps);
  }

  @override
  Future<int?> putAll(String key, AtData value, AtMetaData? metadata) async {
    _refuse(key);
    return _inner.putAll(key, value, metadata);
  }

  @override
  Future<AtMetaData?> getMeta(String key) => _inner.getMeta(key);

  @override
  Future<void> restore(String key, AtData value) => _inner.restore(key, value);

  @override
  Future<Stream<String>> getExpiredKeys() => _inner.getExpiredKeys();

  @override
  Future<bool> deleteExpiredKeys() => _inner.deleteExpiredKeys();

  @override
  Future<DateTime?> nextExpiresAt() => _inner.nextExpiresAt();

  @override
  Future<Stream<String>> peekExpired({DateTime? asOf, int? limit}) =>
      _inner.peekExpired(asOf: asOf, limit: limit);

  @override
  Future<DateTime?> nextAvailableAt({DateTime? asOf}) =>
      _inner.nextAvailableAt(asOf: asOf);

  @override
  Future<Stream<String>> peekNewlyAvailable(
          {required DateTime since, DateTime? asOf, int? limit}) =>
      _inner.peekNewlyAvailable(since: since, asOf: asOf, limit: limit);

  @override
  Future<Stream<String>> getKeys({String? regex}) =>
      _inner.getKeys(regex: regex);

  @override
  Future<Stream<String>> scanKeys(KeyPattern pattern,
          {bool includeExpired = false,
          OrderByKey? orderBy,
          int? limit,
          int? skip}) =>
      _inner.scanKeys(pattern,
          includeExpired: includeExpired,
          orderBy: orderBy,
          limit: limit,
          skip: skip);

  @override
  Future<bool> exists(String key) => _inner.exists(key);

  @override
  Future<Map<String, AtData>> getMany(List<String> keys) =>
      _inner.getMany(keys);

  @override
  Future<int> removeMany(List<String> keys, {bool skipCommit = false}) =>
      _inner.removeMany(keys, skipCommit: skipCommit);

  @override
  Future<R> transaction<R>(
          Future<R> Function(KeyStoreTxn<String, AtData, dynamic> txn) body) =>
      _inner.transaction(body);

  @override
  Future<AtKeyValueStoreSnapshot<String, AtData, AtMetaData?>> snapshot() =>
      _inner.snapshot();

  @override
  Future<KeyStoreStats> stats() => _inner.stats();

  @override
  Stream<KeyEntry<String, AtData, AtMetaData?>> queryByPath(
          {required KeyPattern keyPattern,
          required Predicate predicate,
          OrderByKey? orderBy,
          int? limit,
          int? skip}) =>
      _inner.queryByPath(
          keyPattern: keyPattern,
          predicate: predicate,
          orderBy: orderBy,
          limit: limit,
          skip: skip);

  @override
  Stream<Object> compact(bool dryRun) => _inner.compact(dryRun);

  void _refuse(String key) {
    if (failingPuts.contains(key)) {
      throw DataStoreException('Refusing to write $key');
    }
  }
}
