import 'package:at_commons/at_commons.dart';
import 'package:at_server_spec/src/verb/verb.dart';

/// The “notify:all” verb: one notification to several atSigns.
/// Deprecated: an atServer no longer serves `notify:all`, so send a “notify” to
/// each recipient instead.
@Deprecated('An atServer no longer serves notify:all. '
    'Send a notify to each recipient instead.')
class NotifyAll extends Verb {
  @override
  String name() => 'notifyAll';

  @override
  String syntax() => VerbSyntax.notifyAll;

  @override
  Verb? dependsOn() {
    return null;
  }

  @override
  String usage() {
    return 'e.g notify:all:@alice,@bob:key1@colin';
  }

  @override
  bool requiresAuth() {
    return false;
  }
}
