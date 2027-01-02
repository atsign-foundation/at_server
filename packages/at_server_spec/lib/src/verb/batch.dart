import 'package:at_server_spec/at_verb_spec.dart';
import 'package:at_commons/at_commons.dart';

/// Batch verb is used for executing multiple verbs at a time.
///
/// syntax: `batch:[abortOnFailure:]<json with commands>`
///
/// The `abortOnFailure` flag is optional and read in any letter case. With it,
/// no command runs after the first one that fails. A command fails when its
/// entry in the reply carries an error code; an entry that was not run carries
/// `skipped` and no response. A delete of a record that is not stored and a
/// notify the atServer has accepted have not failed. A lookup of a record that
/// is not stored has; an llookup of one that is stored but not active, by its
/// ttb or ttl, answers no data and has not.
class Batch extends Verb {
  @override
  String name() => 'batch';

  /// The pattern of a `batch` command, whose `json` group includes the flag
  /// when there is one.
  @override
  String syntax() => VerbSyntax.batch;

  @override
  Verb dependsOn() {
    return Pkam();
  }

  @override
  String usage() {
    return 'e.g batch:[{"id":1, "command":"update:location@alice newyork"},{"id":2, "command":"delete:location@alice"}] or batch:abortOnFailure:[...]';
  }

  @override
  bool requiresAuth() {
    return true;
  }
}
