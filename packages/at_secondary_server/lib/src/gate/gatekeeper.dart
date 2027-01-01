import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/gate/gate_store.dart';
import 'package:at_secondary/src/utils/logging_util.dart';
import 'package:at_secondary/src/verb/syntax/characters.dart';
import 'package:at_utils/at_logger.dart';
import 'package:meta/meta.dart';
import 'package:mutex/mutex.dart';

/// How an atSign's gate treats a namespace that no rule covers: every atSign is
/// admitted, or only those recorded as admitted.
enum GateDefault { ungated, closed }

/// The gate's answer for one exchange with another atSign.
enum GateVerdict { admitted, notAccepted }

/// The operator's caps on what one atSign's gate may hold. Lowering one refuses
/// growth past it and leaves what is held.
class GateLimits {
  /// How many namespaces one atSign may have with a rule or recorded
  /// admissions.
  final int maxNamespaces;

  /// How many atSigns one namespace may admit.
  final int maxAdmitted;

  /// How many atSigns the atSign-wide admitted set may hold.
  final int maxAdmittedEverywhere;

  const GateLimits({
    this.maxNamespaces = 1000,
    this.maxAdmitted = 10000,
    this.maxAdmittedEverywhere = 10000,
  });
}

/// What the gate holds for one namespace: a [ClosedRule], or the
/// [RecordedAdmissions] of a namespace that has no rule.
sealed class GateEntry {
  /// The atSigns admitted in the namespace, which cannot be modified.
  final Set<Atsign> admitted;

  GateEntry(Iterable<Atsign> admitted) : admitted = Set.unmodifiable(admitted);

  /// This kind of entry, holding [admitted] instead.
  GateEntry _holding(Iterable<Atsign> admitted) => switch (this) {
        ClosedRule() => ClosedRule(admitted),
        RecordedAdmissions() => RecordedAdmissions(admitted),
      };
}

/// The rule of a closed namespace, which refuses every atSign but those
/// [admitted].
final class ClosedRule extends GateEntry {
  ClosedRule(super.admitted);
}

/// Admissions recorded in a namespace that has no rule. They decide only where
/// no rule covers the namespace and the default is closed, and a rule set on
/// the namespace starts from them.
final class RecordedAdmissions extends GateEntry {
  RecordedAdmissions(super.admitted);
}

/// An atSign's gate: its default, a rule or recorded admissions per namespace,
/// and an atSign-wide admitted set, deciding every exchange with another
/// atSign.
///
/// Every change runs under one mutex and is written to the [GateStore] before
/// it takes effect; a check only reads, and takes none. A [GateStore] serves
/// one gatekeeper, since two would overwrite each other's changes.
///
/// Namespaces and keys may be given in any letter case. A namespace is compared
/// as [canonicalAtKey] folds it: lower-cased, every space (U+0020) removed
/// wherever it stands, and other blank characters trimmed from its ends alone.
/// The keystore trims the ends of a whole key, so a key holding such a blank
/// may be decided otherwise than the keystore folds it.
///
/// A rule or an admission covers its own namespace and every one beneath it, so
/// one on `chat` covers `group.chat` and not `mychat`.
class Gatekeeper {
  /// The most characters a namespace with a rule or recorded admissions may
  /// have, the same for every atSign and keystore.
  ///
  /// It is what the keystores' 248-character limit on a key leaves beside
  /// `local:`, a suffix of up to 16 characters naming the record, and the
  /// longest atSign. The 16 is more than the 10 of `.rule.gate`, leaving room
  /// for a longer record suffix under the same bound.
  ///
  /// The Hive keystore counts a key's UTF-7 encoding, in which an atSign with
  /// non-ASCII characters takes up to 114 characters; one that takes more
  /// cannot store its server authentication signing key there.
  static const int maxNamespaceLength = 112;

  /// The one key with no namespace that admission anywhere lets through.
  static const String _sharedKeyName = 'shared_key';

  @visibleForTesting
  static final AtSignLogger logger = AtSignLogger('Gatekeeper');

  /// What [canonicalAtKey] takes out of a key wherever it stands.
  static const int _space = 0x20;

  /// The caps a change is refused for passing.
  final GateLimits limits;
  final GateStore? _store;
  GateDefault _default;
  final Map<String, GateEntry> _entries = {};
  Set<Atsign> _admittedEverywhere = const {};
  final Mutex _writes = Mutex();

  /// Removes what this atSign holds only while its exchanges reach the atSign it
  /// is from. [removeNotReached] runs it, and so does a change that may have
  /// ended an admission, once in effect and before it completes. It does not
  /// throw, and makes no change to the gate.
  Future<void> Function()? onAdmissionLost;

  /// A gate with no rule and nobody admitted, whose changes are held in memory
  /// only.
  Gatekeeper(
      {GateDefault defaultMode = GateDefault.ungated,
      this.limits = const GateLimits()})
      : _default = defaultMode,
        _store = null;

  Gatekeeper._(GateStore this._store, this._default, this.limits);

  /// The gate [store] last wrote. Only when no default is recorded is
  /// [startingDefault] asked for one, which is recorded before the gate is
  /// returned.
  ///
  /// Throws [GateRecordException] when a record cannot be read; nothing is
  /// recorded then.
  static Future<Gatekeeper> load(GateStore store,
      {required Future<GateDefault> Function() startingDefault,
      GateLimits limits = const GateLimits()}) async {
    final GateRecords records = await store.load();
    GateDefault? defaultMode = records.defaultMode;
    if (defaultMode == null) {
      defaultMode = await startingDefault();
      await store.putDefault(defaultMode);
    }
    return Gatekeeper._(store, defaultMode, limits)
      .._entries.addAll(records.entries)
      .._admittedEverywhere = Set.unmodifiable(records.admittedEverywhere);
  }

  /// Whether [namespace] is dot-separated labels of letters, digits,
  /// underscores and hyphens, none of them empty.
  static bool isNamespace(String namespace) => namespace
      .split('.')
      .every((label) => label.isNotEmpty && label.codeUnits.every(isIdChar));

  /// What decides a namespace that no rule covers.
  GateDefault get defaultMode => _default;

  /// The atSigns admitted wherever the closed default decides, and in no closed
  /// namespace, as they are now; the set cannot be modified.
  Set<Atsign> get admittedEverywhere => _admittedEverywhere;

  /// The namespaces with a rule or recorded admissions, sorted.
  List<String> get namespaces => _entries.keys.toList()..sort();

  /// What the gate holds now for exactly [namespace], or null when it has no
  /// rule and no recorded admission.
  GateEntry? entryFor(String namespace) => _entries[canonicalAtKey(namespace)];

  /// The namespace above [namespace] whose rule decides it, or null when
  /// [namespace] has a rule of its own or no rule covers it.
  String? governedBy(String namespace) =>
      entryFor(namespace) is ClosedRule ? null : _ruleCovering(namespace);

  /// The verdict for an exchange with [other], in either direction, about
  /// [atKey], which may carry its scope and its owner.
  ///
  /// The namespace of [atKey] decides, as [check] says. Where it has none, the
  /// ungated default admits every atSign. The closed default admits [other] only
  /// to an exchange about a shared encryption key: a lookup or a notification of
  /// `shared_key`, with or without the atSign it is shared with and its owner,
  /// or its place in what a scan or `notify:list` answers. [other] must then be
  /// admitted somewhere the admission takes effect: by a rule, among admissions
  /// recorded where no rule covers them, or atSign-wide.
  GateVerdict checkKey(String atKey, Atsign other) {
    final String? namespace = _namespaceOf(atKey);
    if (namespace != null) {
      return check(namespace, other);
    }
    return _default == GateDefault.ungated ||
            _isSharedKey(atKey) && _isAdmittedSomewhere(other)
        ? GateVerdict.admitted
        : GateVerdict.notAccepted;
  }

  /// The standing [other] has in [namespace] now, which decides every exchange
  /// with it there. [checkKey] takes a key.
  ///
  /// The most specific rule covering [namespace] decides. Where none does, the
  /// default decides, and under `closed` admits the atSigns recorded on any
  /// namespace covering [namespace] and the atSign-wide admitted set. The
  /// owner's own atSign is decided like any other.
  GateVerdict check(String namespace, Atsign other) {
    final String? ruled = _ruleCovering(namespace);
    final bool admitted = ruled != null
        ? _entries[ruled]!.admitted.contains(other)
        : _default == GateDefault.ungated ||
            _admittedEverywhere.contains(other) ||
            _covering(namespace)
                .any((n) => _entries[n]!.admitted.contains(other));
    return admitted ? GateVerdict.admitted : GateVerdict.notAccepted;
  }

  /// Whether [other] is admitted to an exchange about [atKey], as [checkKey]
  /// decides it.
  bool admits(String atKey, Atsign other) =>
      checkKey(atKey, other) == GateVerdict.admitted;

  /// Lets an exchange from [other] about [atKey] go ahead, or logs that it is
  /// refused and throws [NotAcceptedException], which names neither.
  void requireAccepted(String atKey, Atsign other) {
    if (!admits(atKey, other)) {
      logger.info('Not accepting an exchange from $other about'
          ' ${sanitiseForLogging(atKey)}');
      throw NotAcceptedException('This atServer does not accept the exchange');
    }
  }

  /// Lets this atSign's own exchange with [other] about [atKey] go ahead, or
  /// throws [NotAcceptedException].
  void requireReaches(String atKey, Atsign other) {
    if (!admits(atKey, other)) {
      throw NotAcceptedException(
          "This atSign's gate does not let it reach $other there");
    }
  }

  /// Whether there is any namespace in which this atSign's own exchanges reach
  /// [other].
  bool reachesAnywhere(Atsign other) =>
      _default == GateDefault.ungated || _isAdmittedSomewhere(other);

  /// Whether the gate refuses no exchange: its default is ungated and it has no
  /// rule.
  bool get refusesNothing =>
      _default == GateDefault.ungated &&
      !_entries.values.any((entry) => entry is ClosedRule);

  /// Switches the default.
  Future<void> setDefault(GateDefault mode) => _writes.protect(
      () => _commit((store) => store.putDefault(mode), () => _default = mode));

  /// Closes [namespace], keeping its admitted set, and admits [admit] there when
  /// given. A rule set where admissions are recorded starts from them.
  ///
  /// Throws [InvalidSyntaxException] when [namespace] is not one, and
  /// [IllegalArgumentException] when it is longer than [maxNamespaceLength], or
  /// when the change would pass one of the atSign's caps; nothing changes then.
  Future<void> close(String namespace, {Atsign? admit}) =>
      _writes.protect(() async {
        final String folded = _fold(namespace);
        final Set<Atsign> admitted = _entryToGrow(folded).admitted;
        await _putEntry(
            folded,
            ClosedRule(admit == null
                ? admitted
                : _grown(admitted, admit, limits.maxAdmitted,
                    '$folded already admits')));
      });

  /// Takes [namespace]'s rule away, keeping its admitted set as admissions
  /// recorded there. A namespace with no rule is left as it is.
  ///
  /// Throws [InvalidSyntaxException] when [namespace] is not one.
  Future<void> removeRule(String namespace) => _writes.protect(() async {
        final String folded = _fold(namespace);
        final GateEntry? existing = _entries[folded];
        if (existing is ClosedRule) {
          await _putEntry(folded, RecordedAdmissions(existing.admitted));
        }
      });

  /// Admits [other] in [namespace]. Where [namespace] has no rule, the admission
  /// is recorded there without creating one.
  ///
  /// Throws [InvalidSyntaxException] when [namespace] is not one, and
  /// [IllegalArgumentException] when it is longer than [maxNamespaceLength], or
  /// when the admission would pass one of the atSign's caps; nothing changes
  /// then.
  Future<void> admit(String namespace, Atsign other) =>
      _writes.protect(() async {
        final String folded = _fold(namespace);
        final GateEntry entry = _entryToGrow(folded);
        await _putEntry(
            folded,
            entry._holding(_grown(entry.admitted, other, limits.maxAdmitted,
                '$folded already admits')),
            onlyAdmits: true);
      });

  /// Takes [other] out of [namespace]'s admitted set. A namespace with no rule
  /// whose last recorded admission goes is forgotten.
  ///
  /// Throws [InvalidSyntaxException] when [namespace] is not one.
  Future<void> remove(String namespace, Atsign other) =>
      _writes.protect(() async {
        final String folded = _fold(namespace);
        final GateEntry? existing = _entries[folded];
        if (existing != null) {
          await _putEntry(folded,
              existing._holding(existing.admitted.where((a) => a != other)));
        }
      });

  /// Puts [other] in the atSign-wide admitted set: it is admitted wherever the
  /// closed default decides, and in no closed namespace.
  ///
  /// Throws [IllegalArgumentException] when the set is full; nothing changes
  /// then.
  Future<void> admitEverywhere(Atsign other) =>
      _writes.protect(() => _putAdmittedEverywhere(
          _grown(_admittedEverywhere, other, limits.maxAdmittedEverywhere,
              'The atSign-wide admitted set already holds'),
          onlyAdmits: true));

  /// Takes [other] out of the atSign-wide admitted set. What a namespace admits
  /// stays.
  Future<void> removeEverywhere(Atsign other) => _writes.protect(() =>
      _putAdmittedEverywhere(_admittedEverywhere.where((a) => a != other)));

  /// Has [onAdmissionLost] remove what the gate no longer reaches, unless the
  /// gate refuses nothing.
  Future<void> removeNotReached() async {
    if (!refusesNothing) {
      await onAdmissionLost?.call();
    }
  }

  /// Whether [atKey] is a shared encryption key, with or without the atSign it
  /// is shared with and its owner. One with any other scope is not.
  static bool _isSharedKey(String atKey) {
    final String key = canonicalAtKey(atKey);
    final int name = key.startsWith('@') ? key.indexOf(':') + 1 : 0;
    final int owner = key.lastIndexOf('@');
    return key.substring(name, owner > name ? owner : key.length) ==
        _sharedKeyName;
  }

  /// What follows the first dot of [atKey]'s name, its scope and owner left
  /// out, or null when its name has no dot.
  static String? _namespaceOf(String atKey) {
    final int scope = atKey.lastIndexOf(':');
    final int owner = atKey.lastIndexOf('@');
    final int end = owner > scope ? owner : atKey.length;
    final int dot = atKey.indexOf('.', scope + 1);
    return dot < 0 || dot >= end ? null : atKey.substring(dot + 1, end);
  }

  /// The nearest namespace at or above [namespace] that has a rule, or null.
  String? _ruleCovering(String namespace) {
    for (final String candidate in _covering(namespace)) {
      if (_entries[candidate] is ClosedRule) {
        return candidate;
      }
    }
    return null;
  }

  /// The namespaces at or above [namespace] that the gate holds an entry for,
  /// the most specific first.
  Iterable<String> _covering(String namespace) sync* {
    // NOTE folding a namespace and hashing each of its suffixes cost by length,
    // so only its end, where every entry that could cover it lies, is read.
    // Where that cuts it, the first candidate is longer than any entry.
    int start = namespace.length;
    for (int kept = 0; start > 0 && kept <= maxNamespaceLength; start--) {
      if (namespace.codeUnitAt(start - 1) != _space) {
        kept++;
      }
    }
    final String end = canonicalAtKey(namespace.substring(start));
    int dot = -1;
    do {
      final String candidate = end.substring(dot + 1);
      if (_entries.containsKey(candidate)) {
        yield candidate;
      }
      dot = end.indexOf('.', dot + 1);
    } while (dot >= 0);
  }

  /// Whether [other] is admitted by a rule, among admissions recorded where no
  /// rule covers them, or atSign-wide.
  bool _isAdmittedSomewhere(Atsign other) =>
      _admittedEverywhere.contains(other) ||
      _entries.entries.any((e) =>
          e.value.admitted.contains(other) &&
          (e.value is ClosedRule || _ruleCovering(e.key) == null));

  /// [namespace] as the keystore folds it.
  ///
  /// Throws [InvalidSyntaxException] when it is not a namespace.
  static String _fold(String namespace) {
    if (!isNamespace(namespace)) {
      throw InvalidSyntaxException('$namespace is not a namespace');
    }
    return canonicalAtKey(namespace);
  }

  /// What the gate holds for [namespace], or an entry that admits nobody when
  /// it holds nothing and may hold one more.
  GateEntry _entryToGrow(String namespace) {
    final GateEntry? existing = _entries[namespace];
    if (existing != null) {
      return existing;
    }
    if (namespace.length > maxNamespaceLength) {
      throw IllegalArgumentException(
          'A namespace with a rule or recorded admissions may have at most'
          ' $maxNamespaceLength characters');
    }
    if (_entries.length >= limits.maxNamespaces) {
      throw IllegalArgumentException(
          'This atSign already has ${limits.maxNamespaces} namespaces with a'
          ' rule or recorded admissions, the most it may have');
    }
    return RecordedAdmissions(const []);
  }

  /// [admitted] and [other], or an [IllegalArgumentException] that begins with
  /// [full] when that is more than [most].
  static Iterable<Atsign> _grown(
      Set<Atsign> admitted, Atsign other, int most, String full) {
    if (!admitted.contains(other) && admitted.length >= most) {
      throw IllegalArgumentException('$full $most atSigns, the most it may');
    }
    return admitted.followedBy([other]);
  }

  /// Puts [entry] in place for [namespace], or forgets the namespace when
  /// [entry] is no rule and admits nobody.
  Future<void> _putEntry(String namespace, GateEntry entry,
          {bool onlyAdmits = false}) =>
      entry is RecordedAdmissions && entry.admitted.isEmpty
          ? _commit((store) => store.deleteEntry(namespace),
              () => _entries.remove(namespace))
          : _commit((store) => store.putEntry(namespace, entry),
              () => _entries[namespace] = entry,
              onlyAdmits: onlyAdmits);

  Future<void> _putAdmittedEverywhere(Iterable<Atsign> atSigns,
      {bool onlyAdmits = false}) {
    final Set<Atsign> admitted = Set.unmodifiable(atSigns);
    return _commit((store) => store.putAdmittedEverywhere(admitted),
        () => _admittedEverywhere = admitted,
        onlyAdmits: onlyAdmits);
  }

  /// Writes a change to the store with [write], then puts it into effect with
  /// [apply]. Every change to the gate takes effect here, and none does when its
  /// write fails. Unless the change [onlyAdmits], what it leaves out of reach is
  /// then removed.
  Future<void> _commit(
      Future<void> Function(GateStore store) write, void Function() apply,
      {bool onlyAdmits = false}) async {
    final GateStore? store = _store;
    if (store != null) {
      await write(store);
    }
    apply();
    if (!onlyAdmits) {
      await removeNotReached();
    }
  }
}
