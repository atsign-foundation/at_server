import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:meta/meta.dart';
import 'package:mutex/mutex.dart';

/// A lock for each record, whatever the case or spaces its key is spelled
/// with, which is held in memory only while it is in use. Not re-entrant.
class RecordLocks {
  final Map<String, _RecordLock> _inUse = {};

  /// Runs [action] while no other action given for the record [key] runs, in
  /// the order they were given, and returns what it returns.
  Future<T> protect<T>(String key, Future<T> Function() action) async {
    final String record = canonicalAtKey(key);
    final _RecordLock lock = _inUse.putIfAbsent(record, _RecordLock.new);
    lock.users++;
    try {
      return await lock.mutex.protect(action);
    } finally {
      lock.users--;
      if (lock.users == 0) {
        _inUse.remove(record);
      }
    }
  }

  /// How many records' locks are held.
  int get inUse => _inUse.length;

  /// How many actions hold the lock of the record [key] or wait for it.
  @visibleForTesting
  int usersOf(String key) => _inUse[canonicalAtKey(key)]?.users ?? 0;
}

class _RecordLock {
  final Mutex mutex = Mutex();
  int users = 0;
}
