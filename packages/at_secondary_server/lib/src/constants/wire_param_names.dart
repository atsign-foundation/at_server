/// Names of fields the parser reads that have no `AtConstants` entry. Each
/// string must match the field's name in `CommandVerb` exactly: the name is
/// the only link between the parser and the handler that reads the field.
class WireParams {
  // Don't instantiate.
  WireParams._();

  /// `:nc` on update / update:meta / update:json / delete.
  static const String noCommit = 'noCommit';

  /// `:expect:` on update, `none` or a version.
  static const String expect = 'expect';

  /// `:dAt:<ISO 8601 UTC>` on delete.
  static const String deletedAt = 'deletedAt';

  /// `:eAt:<ISO 8601 UTC>` in the metadata fragment.
  static const String expiresAt = 'expiresAt';

  /// `:aAt:<ISO 8601 UTC>` in the metadata fragment.
  static const String availableAt = 'availableAt';

  /// `:cl` on scan.
  static const String commitLog = 'commitLog';
}
