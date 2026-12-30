import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

/// Keeps, in the atServer's own keystore, which records shared with other
/// atSigns have a current state their recipients have not acknowledged.
///
/// Each method that takes a `recordKey` is called while holding that record's
/// lock. One hold covers [noteUpdate] or [noteDelete] and the change to the
/// record it comes before, so that neither [whatIsOwed] nor [acknowledged]
/// runs between the two. [listAll] needs no lock.
class OwedRecordStates {
  /// Keeps its entries in the given keystore, as private records of the given
  /// atSign.
  OwedRecordStates(this._keyStore, this._atSign);

  static const String _namespace = '__owed';

  final AtKeyValueStore<String, AtData, AtMetaData?> _keyStore;
  final Atsign _atSign;

  /// Whether [atKey], however it is spelled, is in the namespace in which
  /// what is owed is kept.
  static bool isEntry(String atKey) =>
      canonicalAtKey(atKey).contains('.$_namespace@');

  /// Whether anything is owed of [recordKey].
  Future<bool> isOwed(String recordKey) async =>
      await _entryOf(recordKey) != null;

  /// Notes, before an update of [recordKey] is stored, that its state is owed
  /// under a new id. Throws what the keystore throws when it cannot be noted.
  Future<void> noteUpdate(String recordKey) async {
    final _Entry? owed = await _entryOf(recordKey);
    String? priorDeleteId = owed?.priorDeleteId;
    if (owed != null &&
        priorDeleteId == null &&
        await _standing(recordKey) == null) {
      priorDeleteId = owed.isDelete ? owed.id : Uuid().v4();
    }
    await _store((
      recordKey: recordKey,
      id: Uuid().v4(),
      isDelete: false,
      priorDeleteId: priorDeleteId,
      deletedAt: priorDeleteId == null ? null : owed?.deletedAt,
    ));
  }

  /// Notes, before [recordKey] is removed, that its state is owed under a new
  /// id, in place of all that was owed of it, [deletedAt] being the time the
  /// client gives for the delete. Throws what the keystore throws when it
  /// cannot be noted.
  Future<void> noteDelete(String recordKey, {DateTime? deletedAt}) => _store((
        recordKey: recordKey,
        id: Uuid().v4(),
        isDelete: true,
        priorDeleteId: null,
        deletedAt: deletedAt,
      ));

  /// What is to be sent next of [recordKey], as the record stands now; null
  /// when nothing is owed. Takes a new id when the record has gone since it
  /// was noted as updated, or still stands though noted as deleted, so that
  /// no id is sent for both an update and a delete.
  Future<OwedState?> whatIsOwed(String recordKey) async {
    _Entry? owed = await _entryOf(recordKey);
    if (owed == null) {
      return null;
    }
    final String? priorDeleteId = owed.priorDeleteId;
    if (priorDeleteId != null) {
      return OwedDelete(owed.recordKey, priorDeleteId, owed.deletedAt);
    }
    final AtData? record = await _standing(recordKey);
    if (owed.isDelete != (record == null)) {
      owed = (
        recordKey: owed.recordKey,
        id: Uuid().v4(),
        isDelete: record == null,
        priorDeleteId: null,
        deletedAt: null,
      );
      await _store(owed);
    }
    return record == null
        ? OwedDelete(owed.recordKey, owed.id, owed.deletedAt)
        : OwedUpdate(owed.recordKey, owed.id, record);
  }

  /// Ends what is owed of [recordKey] under [id], if no later change has
  /// replaced [id], and returns whether anything of it is still owed.
  Future<bool> acknowledged(String recordKey, String id) async {
    final _Entry? owed = await _entryOf(recordKey);
    if (owed == null) {
      return false;
    }
    if (id == owed.id) {
      await _keyStore.remove(_entryKeyOf(recordKey));
      return false;
    }
    if (id == owed.priorDeleteId) {
      await _store((
        recordKey: owed.recordKey,
        id: owed.id,
        isDelete: owed.isDelete,
        priorDeleteId: null,
        deletedAt: null,
      ));
    }
    return true;
  }

  /// Ends all that is owed of [recordKey] without an acknowledgement.
  Future<void> drop(String recordKey) =>
      _keyStore.remove(_entryKeyOf(recordKey));

  /// The key of every record owed, as last typed, in no particular order.
  Future<List<String>> listAll() async => [
        await for (final String key in await _keyStore.getKeys(
            regex: '^private:[0-9a-f]{32}\\.$_namespace@'))
          if (await _get(key) case final AtData stored)
            _decode(stored).recordKey
      ];

  String _entryKeyOf(String recordKey) {
    final String hash =
        sha256.convert(utf8.encode(canonicalAtKey(recordKey))).toString();
    return 'private:${hash.substring(0, 32)}.$_namespace$_atSign';
  }

  Future<_Entry?> _entryOf(String recordKey) async {
    final AtData? stored = await _get(_entryKeyOf(recordKey));
    return stored == null ? null : _decode(stored);
  }

  /// The record [recordKey], or null when the store holds none or holds one
  /// that has expired.
  Future<AtData?> _standing(String recordKey) async {
    final AtData? record = await _get(recordKey);
    return SecondaryUtil.hasExpired(record?.metaData) ? null : record;
  }

  Future<AtData?> _get(String key) async {
    try {
      return await _keyStore.get(key);
    } on KeyNotFoundException {
      return null;
    }
  }

  _Entry _decode(AtData stored) {
    final Map<String, dynamic> json = jsonDecode(stored.data!);
    final String? deletedAt = json['deletedAt'];
    return (
      recordKey: json['key'],
      id: json['id'],
      isDelete: json['isDelete'] ?? false,
      priorDeleteId: json['priorDeleteId'],
      deletedAt: deletedAt == null ? null : DateTime.parse(deletedAt),
    );
  }

  Future<void> _store(_Entry entry) => _keyStore.put(
      _entryKeyOf(entry.recordKey),
      AtData()
        ..data = jsonEncode({
          'key': entry.recordKey,
          'id': entry.id,
          if (entry.isDelete) 'isDelete': true,
          if (entry.priorDeleteId != null) 'priorDeleteId': entry.priorDeleteId,
          if (entry.deletedAt != null)
            'deletedAt':
                entry.deletedAt!.toUtcMillisecondsPrecision().toIso8601String(),
        }));
}

typedef _Entry = ({
  String recordKey,
  String id,

  /// Whether [id] is that of a delete.
  bool isDelete,

  /// The id of a delete to be sent before what [id] is of.
  String? priorDeleteId,
  DateTime? deletedAt,
});

/// What is to be sent next of one record, under [id].
sealed class OwedState {
  OwedState(this.recordKey, this.id);

  /// The record's key, as last typed.
  final String recordKey;

  /// The id to send this state under.
  final String id;
}

/// The record stands and [record] is its value and metadata.
final class OwedUpdate extends OwedState {
  OwedUpdate(super.recordKey, super.id, this.record);

  /// The record's value and metadata, as stored.
  final AtData record;
}

/// The record is gone, or went away before it was created again.
final class OwedDelete extends OwedState {
  OwedDelete(super.recordKey, super.id, this.deletedAt);

  /// The time the client gave for the delete, if it gave one.
  final DateTime? deletedAt;
}
