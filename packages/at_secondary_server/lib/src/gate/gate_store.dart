import 'dart:async';
import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';

/// An atSign's gate as it was last written.
class GateRecords {
  /// The default, or null when none is recorded.
  final GateDefault? defaultMode;

  /// The rule or recorded admissions of each namespace that has one.
  final Map<String, GateEntry> entries;

  /// The atSign-wide admitted set.
  final Set<Atsign> admittedEverywhere;

  GateRecords(this.defaultMode, this.entries, this.admittedEverywhere);
}

/// A record of an atSign's gate that cannot be read.
class GateRecordException implements Exception {
  /// The record's key.
  final String key;

  /// What is wrong with the record, without anything it holds.
  final String problem;

  /// The record at [key], which has [problem].
  GateRecordException(this.key, this.problem);

  @override
  String toString() => 'GateRecordException: $key $problem';
}

/// Keeps an atSign's gate in its keystore as `local:` records, which never
/// enter the commit log, so they never sync.
class GateStore {
  static const String _prefix = 'local:';
  static const String _entrySuffix = '.rule.gate';

  /// The modes recorded for a namespace with a rule, and for one with only
  /// admissions.
  static const String _closed = 'closed';
  static const String _noRule = 'none';

  /// The keystore that holds the records.
  final AtKeyValueStore<String, AtData, AtMetaData?> keyStore;

  /// The atSign whose gate this is.
  final Atsign atSign;

  /// The records of [atSign]'s gate in [keyStore].
  GateStore(this.keyStore, this.atSign);

  String _entryKey(String namespace) =>
      canonicalAtKey('$_prefix$namespace$_entrySuffix$atSign');
  String get _admittedKey => canonicalAtKey('${_prefix}admitted.gate$atSign');
  String get _defaultKey => canonicalAtKey('${_prefix}default.gate$atSign');

  /// Records the default.
  Future<void> putDefault(GateDefault mode) =>
      _put(_defaultKey, {'default': mode.name});

  /// Records [entry] as all that [namespace] has.
  Future<void> putEntry(String namespace, GateEntry entry) =>
      _put(_entryKey(namespace), {
        'mode': switch (entry) {
          ClosedRule() => _closed,
          RecordedAdmissions() => _noRule,
        },
        'admitted': [for (final Atsign a in entry.admitted) '$a'],
      });

  /// Removes what is recorded for [namespace].
  Future<void> deleteEntry(String namespace) =>
      keyStore.remove(_entryKey(namespace));

  /// Records the atSign-wide admitted set.
  Future<void> putAdmittedEverywhere(Set<Atsign> atSigns) =>
      _put(_admittedKey, {
        'admitted': [for (final Atsign a in atSigns) '$a']
      });

  /// Reads back every record this store has written. A field this atServer does
  /// not know is ignored.
  ///
  /// Throws [GateRecordException] for the first record found that cannot be
  /// read, a mode this atServer does not know included.
  Future<GateRecords> load() async {
    final Map<String, dynamic>? defaultRecord = await _get(_defaultKey);
    final GateDefault? defaultMode = defaultRecord == null
        ? null
        : await _read(_defaultKey, 'has an unknown default',
            () => GateDefault.values.byName(defaultRecord['default']));

    final Map<String, dynamic>? admittedRecord = await _get(_admittedKey);
    final Set<Atsign> admittedEverywhere = admittedRecord == null
        ? {}
        : await _admittedIn(_admittedKey, admittedRecord);

    final Map<String, GateEntry> entries = {};
    final String suffix = canonicalAtKey('$_entrySuffix$atSign');
    await for (final String key in await keyStore
        .scanKeys(KeyPattern(sharedBy: '$atSign', namespace: 'gate'))) {
      if (!key.startsWith(_prefix) || !key.endsWith(suffix)) {
        continue;
      }
      final String namespace =
          key.substring(_prefix.length, key.length - suffix.length);
      if (!Gatekeeper.isNamespace(namespace) ||
          namespace.length > Gatekeeper.maxNamespaceLength) {
        throw GateRecordException(key, 'names no namespace a rule may have');
      }
      final Map<String, dynamic> record = await _get(key) ??
          (throw GateRecordException(key, 'was listed and is not there'));
      final Set<Atsign> admitted = await _admittedIn(key, record);
      entries[namespace] = switch (record['mode']) {
        _closed => ClosedRule(admitted),
        _noRule => RecordedAdmissions(admitted),
        _ => throw GateRecordException(key, 'has an unknown mode'),
      };
    }
    return GateRecords(defaultMode, entries, admittedEverywhere);
  }

  Future<void> _put(String key, Map<String, Object?> record) =>
      keyStore.put(key, AtData()..data = jsonEncode(record));

  /// The record at [key], or null when there is none.
  Future<Map<String, dynamic>?> _get(String key) async {
    final AtData? data = await _read(
        key,
        'cannot be read from the keystore',
        () async =>
            await keyStore.exists(key) ? await keyStore.get(key) : null);
    // NOTE the cast must stay inside the read: without it a record holding null
    // reads as no record, and one holding a bare integer can crash the Dart VM.
    return data == null
        ? null
        : await _read(key, 'is not a JSON object',
            () => jsonDecode(data.data!) as Map<String, dynamic>);
  }

  Future<Set<Atsign>> _admittedIn(String key, Map<String, dynamic> record) =>
      _read(
          key,
          'has an admitted set that is not a list of atSigns',
          () => {
                for (final Object? atSign in record['admitted'] as List)
                  (atSign as String).toAtsign()
              });

  /// What [read] returns, or a [GateRecordException] saying that the record at
  /// [key] has [problem].
  Future<T> _read<T>(
      String key, String problem, FutureOr<T> Function() read) async {
    // NOTE a field of an unexpected type fails with an Error, which is not an
    // Exception. What is caught can quote the record, so it is not passed on.
    try {
      return await read();
    } on Object catch (_, stackTrace) {
      Error.throwWithStackTrace(GateRecordException(key, problem), stackTrace);
    }
  }
}
