import 'package:at_persistence_secondary_server/src/spec/spec.dart';

/// A key-value store which can make a write conditional on the record it
/// would replace.
abstract interface class ConditionalPut {
  /// Stores [value] under [key] only if the record there is as expected: a
  /// null [version] expects no record, a number expects a record whose
  /// [AtMetaData.version] is that number. Answers what [KeyValueStore.put]
  /// answers.
  ///
  /// The decision and the write are one step with respect to every other
  /// write, removal and expiry of [key]. A record is expired from its
  /// expiresAt itself and then counts as no record; one whose ttb has not
  /// passed is a record; one with no version matches no number.
  ///
  /// With a null [version] the write goes over an expired record without
  /// removing it first: the store takes nothing from it for the new record,
  /// no remove hook runs, and the change announced is a [KeyAdded].
  ///
  /// Throws [RecordNotAsExpected] when the expectation does not hold, having
  /// stored nothing, made no commit entry and announced no change. When no
  /// live record is stored, a write under a key that [KeyValueStore.put] would
  /// refuse to create is refused too, and any expired record is left. It
  /// throws [InvalidAtKeyException] or [DataStoreException], or, when a number
  /// is expected, [RecordNotAsExpected].
  ///
  /// A store which does not write the record and its commit entry in one
  /// transaction can throw [DataStoreException] having stored the record
  /// without a new commit entry. The same conditional write is then refused,
  /// so only another write of [key] puts it right.
  ///
  /// The dual-write store judges the record its primary holds, then mirrors
  /// the result to its secondary. When the write to the secondary fails, this
  /// throws and the primary keeps the record, so the same conditional write is
  /// refused; the next write of [key] that is stored puts the secondary right.
  Future<int?> putExpecting(String key, AtData value,
      {required int? version,
      bool skipCommit = false,
      AtAssertedTimestamps? assertedTimestamps});
}

/// Thrown by [ConditionalPut.putExpecting] when the record under the key is
/// not as the write expects.
class RecordNotAsExpected implements Exception {
  const RecordNotAsExpected();

  @override
  String toString() => 'RecordNotAsExpected: the record under the key is not '
      'as the write expects';
}
