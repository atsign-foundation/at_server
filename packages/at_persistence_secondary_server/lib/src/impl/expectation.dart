import 'package:at_persistence_secondary_server/src/spec/spec.dart';

/// Whether a record is stored, [stored], and has not reached its expiresAt at
/// [now].
bool liveRecordStored(AtData? stored, {required DateTime now}) {
  final DateTime? expiresAt = stored?.metaData?.expiresAt;
  return stored != null && (expiresAt == null || expiresAt.isAfter(now));
}

/// Whether a write expecting [version] goes ahead over [stored] at [now]: a
/// null [version] expects no live record.
bool expectationHolds(AtData? stored,
    {required int? version, required DateTime now}) {
  if (!liveRecordStored(stored, now: now)) return version == null;
  return version != null && stored!.metaData?.version == version;
}
