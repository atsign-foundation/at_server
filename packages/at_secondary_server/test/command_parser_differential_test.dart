import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_secondary/src/verb/to.dart';
import 'package:at_server_spec/verbs.dart';
import 'package:test/test.dart';

typedef Fields = Map<String, String>;

/// The verb specification whose pattern reads each verb's commands.
final Map<CommandVerb, Verb> specifications = {
  CommandVerb.from: From(),
  CommandVerb.to: To(),
  CommandVerb.cram: Cram(),
  CommandVerb.pkam: Pkam(),
  CommandVerb.pol: Pol(),
  CommandVerb.updateMeta: UpdateMeta(),
  CommandVerb.update: Update(),
  CommandVerb.delete: Delete(),
  CommandVerb.lookup: Lookup(),
  CommandVerb.plookup: ProxyLookup(),
  CommandVerb.llookup: LocalLookup(),
  CommandVerb.scan: Scan(),
  CommandVerb.notifyList: NotifyList(),
  CommandVerb.notifyStatus: NotifyStatus(),
  CommandVerb.notifyFetch: NotifyFetch(),
  CommandVerb.notifyRemove: NotifyRemove(),
  CommandVerb.notify: Notify(),
  CommandVerb.monitor: Monitor(),
  CommandVerb.syncFrom: SyncFrom(),
  CommandVerb.batch: Batch(),
  CommandVerb.enroll: Enroll(),
  CommandVerb.otp: Otp(),
  CommandVerb.keys: Keys(),
  CommandVerb.config: Config(),
  CommandVerb.stats: Stats(),
  CommandVerb.info: Info(),
  CommandVerb.noop: NoOp(),
};

final Map<CommandVerb, RegExp> patterns = specifications.map((verb, spec) =>
    MapEntry(verb, RegExp(spec.syntax(), caseSensitive: false)));

/// The groups of a verb's pattern that are not fields of the grammar.
const Map<CommandVerb, Set<String>> groupsThatAreNotFields = {
  CommandVerb.delete: {'publicScope'},
  CommandVerb.llookup: {'publicScope'},
  CommandVerb.notify: {'publicScope'},
  CommandVerb.keys: {
    'visibility', 'namespace', 'appName', 'deviceName', 'keyType', //
    'encryptionKeyName', 'keyValue',
  },
};

/// The fields of the grammar that are not groups of a verb's pattern.
const Map<CommandVerb, Set<String>> fieldsThatAreNotGroups = {
  CommandVerb.update: {'expect'},
};

/// The fields that hold a word the grammar gives the spelling of.
const Set<String> spelledFields = {
  'ccd', 'isBinary', 'isEncrypted', 'immutable', 'signingAlgo', 'force', //
  'priority', 'operation', 'bypassCache', 'showhidden', 'messageType',
  'strategy', 'ephemeral', 'strict', 'selfNotifications', 'multiplexed',
};

/// The fields [verb]'s pattern reads in [command], as its handler takes them,
/// or null where it does not match.
Fields? byPattern(CommandVerb verb, String command) {
  final RegExpMatch? match = patterns[verb]!.firstMatch(command);
  if (match == null) return null;
  final Fields fields = {
    for (final name in match.groupNames)
      if (match.namedGroup(name) != null) name: match.namedGroup(name)!
  };
  if (verb == CommandVerb.delete || verb == CommandVerb.llookup) {
    fields.remove('publicScope');
    if (command.contains('public:')) fields['isPublic'] = 'true';
    if (command.contains('cached:')) fields['isCached'] = 'true';
  }
  // The pattern's id list begins with a colon, which the handler drops.
  if (verb == CommandVerb.stats && fields.containsKey('statId')) {
    fields['statId'] = fields['statId']!.substring(1);
  }
  if (fields['keyValue'] == '') fields.remove('keyValue');
  return fields;
}

/// The fields the parser reads in [command], or null where it refuses it.
Fields? byParser(String command) => switch (parseCommand(command)) {
      CommandFields(:final fields) => {
          for (final MapEntry(:key, :value) in fields.entries)
            if (value != null) key: value
        },
      CommandRefusal() => null,
    };

bool sameFields(Fields? a, Fields? b) => a == null || b == null
    ? a == b
    : a.length == b.length &&
        a.entries.every((field) => b[field.key] == field.value);

/// A command the pattern and the parser read differently.
class Difference {
  final CommandVerb verb;
  final String command;

  /// What the pattern reads, or null where it does not match.
  final Fields? pattern;

  /// What the parser reads, or null where it refuses the command.
  final Fields? parser;

  Difference(this.verb, this.command, this.pattern, this.parser);

  bool get refused => pattern != null && parser == null;
  bool get accepted => pattern == null && parser != null;
  bool get readOtherwise => pattern != null && parser != null;

  /// Whether the pattern matches less than the whole command.
  bool get matchedInPart =>
      patterns[verb]!.firstMatch(command)!.end < command.length;

  bool matches(String regex) =>
      RegExp(regex, caseSensitive: false).hasMatch(command);

  @override
  String toString() => '${jsonEncode(command)}: '
      'pattern ${jsonEncode(pattern)}, parser ${jsonEncode(parser)}';
}

/// A class of difference the grammar states.
class Expected {
  /// The rule, in one line.
  final String rule;

  /// A command the rule explains.
  final String example;

  final bool Function(Difference) explains;

  /// The verbs the rule is of, or empty for all.
  final Set<CommandVerb> verbs;

  const Expected(this.rule, this.example, this.verbs, this.explains);

  bool covers(Difference difference) =>
      (verbs.isEmpty || verbs.contains(difference.verb)) &&
      explains(difference);
}

const String lineTerminators = '\n\r\u2028\u2029';

bool holdsLineTerminator(String? text) =>
    text != null && text.codeUnits.any(lineTerminators.codeUnits.contains);

bool isOneCharacter(String? key) => key != null && key.runes.length == 1;

String withoutPrivateOrLocal(String key) =>
    key.replaceFirst(RegExp('^(private|local):', caseSensitive: false), '');

/// [key], of a lookup: or llookup:, without the prefixes the grammar allows.
String withoutPrefixes(CommandVerb verb, String key) {
  if (verb == CommandVerb.llookup) return withoutPrivateOrLocal(key);
  if (verb == CommandVerb.plookup) return key;
  final rest = key.replaceFirst(RegExp('^cached:'), '');
  final unscoped = rest.replaceFirst(RegExp(r'^(public|@[^:@\s]+):'), '');
  return unscoped == rest ? withoutPrivateOrLocal(rest) : unscoped;
}

bool beginsJson(String? text, [String opening = '{']) =>
    (text ?? '').trimLeft().startsWith(opening);

/// Whether [text] begins JSON only once white space other than spaces and tabs
/// is stripped.
bool beginsJsonAfterOtherSpace(String? text, String opening) =>
    beginsJson(text, opening) &&
    !text!.replaceFirst(RegExp(r'^[ \t]*'), '').startsWith(opening);

bool isNegative(String? number) => (number ?? '').startsWith('-');

bool isNamespaceListing(Fields? fields) =>
    const {'listns', 'infons'}.contains(fields?['operation']?.toLowerCase());

/// The differences the grammar states, the first that covers one naming it.
final List<Expected> expected = [
  // What the parser refuses.
  Expected(
      'a line terminator is refused outside a notify: key and what follows '
          'messageType:text:',
      'llookup:pho\rne@alice',
      {...CommandVerb.values}..remove(CommandVerb.notify),
      (it) => it.refused && holdsLineTerminator(it.command)),
  Expected(
      'a negative ttl or ttb, or a ttr below -1, is refused',
      'update:ttl:-1:phone@alice v',
      const {},
      (it) =>
          it.refused &&
          (isNegative(it.pattern!['ttl']) ||
              isNegative(it.pattern!['ttb']) ||
              isNegative(it.pattern!['ttr']) && it.pattern!['ttr'] != '-1')),
  Expected(
      'an atSign with a second "@", or with no name, is refused',
      'to:@a@b',
      const {CommandVerb.to},
      (it) =>
          it.refused && RegExp(r'^@?$|.@').hasMatch(it.pattern!['atSign']!)),
  Expected(
      'a batch: that does not begin "[" is refused',
      'batch:x',
      const {CommandVerb.batch},
      (it) => it.refused && !beginsJson(it.pattern!['json'], '[')),
  Expected(
      'an update:json: that does not begin "{" is refused',
      'update:json:x',
      const {CommandVerb.update},
      (it) =>
          it.refused &&
          it.pattern!['json'] != null &&
          !beginsJson(it.pattern!['json'])),
  Expected(
      'a colon, "@" or space in an enrollment id or a signature is refused',
      'pkam:enrollmentId:a:b:SIG',
      const {CommandVerb.pkam},
      (it) =>
          it.refused &&
          RegExp(r'[:@\s]').hasMatch('${it.pattern!['enrollmentId'] ?? ''}'
              '${it.pattern!['signature']}')),
  Expected(
      'a key that begins privatekey: is refused with a scope or an owner',
      'delete:privatekey:at_secret@alice',
      const {CommandVerb.update, CommandVerb.delete},
      (it) =>
          it.refused &&
          (it.pattern!['atKey'] ?? '').toLowerCase().startsWith('privatekey:')),
  Expected(
      'an update: that names no owner is refused',
      'update:phone v',
      const {CommandVerb.update},
      (it) =>
          it.refused &&
          it.pattern!['atSign'] == null &&
          it.pattern!['json'] == null),
  Expected(
      'a space in the key of an update:meta: is refused',
      'update:meta:my key@alice',
      const {CommandVerb.updateMeta},
      (it) => it.refused && it.pattern!['atKey']!.contains(RegExp(r'\s'))),
  Expected(
      'a key holding a blank is refused on the verbs that only read it',
      'llookup:my key@alice',
      const {CommandVerb.lookup, CommandVerb.llookup},
      (it) => it.refused && it.pattern!['atKey']!.contains(RegExp(r'\s'))),
  Expected(
      'a ":" or "@" in a key, where no key has one, is refused, as is a prefix '
          'with no key after it',
      'llookup:foo:bar@alice',
      const {CommandVerb.lookup, CommandVerb.plookup, CommandVerb.llookup},
      (it) =>
          it.refused &&
          RegExp(r'^$|[:@]')
              .hasMatch(withoutPrefixes(it.verb, it.pattern!['atKey']!))),
  Expected(
      'text before a second "scan" is refused',
      'scan:bogus:scan',
      const {CommandVerb.scan},
      (it) =>
          it.refused && patterns[it.verb]!.firstMatch(it.command)!.start > 0),
  Expected(
      'a limit or skipDeletesUntil out of its place, or not a number, is '
          'refused',
      'sync:from:5:limit:x',
      const {CommandVerb.syncFrom},
      (it) =>
          it.refused &&
          RegExp('^(limit|skipDeletesUntil):', caseSensitive: false)
              .hasMatch(it.pattern!['regex'] ?? '')),
  Expected(
      'a notify: that names no recipient is refused',
      'notify:public:phone@alice:v',
      const {CommandVerb.notify},
      (it) => it.refused && it.pattern!['forAtSign'] == null),
  Expected(
      'an id of more than 36 characters is refused',
      'notify:id:abcdefghijklmnopqrstuvwxyz-0123456789:@bob:phone@alice',
      const {CommandVerb.notify},
      (it) => it.refused && (it.pattern!['id'] ?? '').length > 36),
  Expected(
      'a notify: value with no owner is refused',
      'notify:@bob:phone:me@example.com hi',
      const {CommandVerb.notify},
      (it) =>
          it.refused &&
          it.pattern!['value'] != null &&
          it.pattern!['atSign'] == null),
  Expected(
      'a date not written in full is refused, as is a third date',
      'notify:list:2026-foo',
      const {CommandVerb.notifyList},
      (it) =>
          it.refused &&
          it.matches(r'^notify:list(:\d{4}-\d\d-\d\d){0,2}:\d{4}-')),
  Expected(
      'text after notify:list or its last part is refused, a ":" with no '
          'filter after it included',
      'notify:list wavi',
      const {CommandVerb.notifyList},
      (it) => it.refused && it.matchedInPart),
  Expected(
      'an id with a character no id has, or with text after it, is refused',
      'notify:status:foo.bar',
      const {
        CommandVerb.notifyStatus,
        CommandVerb.notifyFetch,
        CommandVerb.notifyRemove,
      },
      (it) => it.refused && it.matches(r'^notify:\w+:.*[^\w-]')),
  Expected(
      'a sub-verb not in lower case is refused',
      'otp:LIST',
      const {CommandVerb.enroll, CommandVerb.otp, CommandVerb.info},
      (it) => it.refused && RegExp(r'^\w+:[a-z]*[A-Z]').hasMatch(it.command)),
  Expected(
      'listns or infons with no namespace, or with text after it, is refused',
      'enroll:listns:wavi:x',
      const {CommandVerb.enroll},
      (it) => it.refused && isNamespaceListing(it.pattern)),
  Expected(
      'text between an enroll: operation and its JSON is refused, as is a '
          'last ":" with no JSON after it',
      'enroll:request:wavi:{"a":1}',
      const {CommandVerb.enroll},
      (it) =>
          it.refused &&
          (it.pattern!['listNamespace'] != null ||
              !beginsJson(it.pattern!['enrollParams']))),
  Expected(
      'white space other than a space or a tab before a JSON is refused',
      'batch:\u000b[1]',
      const {CommandVerb.update, CommandVerb.batch, CommandVerb.enroll},
      (it) =>
          it.refused &&
          beginsJsonAfterOtherSpace(
              it.pattern!['json'] ?? it.pattern!['enrollParams'],
              it.verb == CommandVerb.batch ? '[' : '{')),
  Expected(
      'otp:put with no passcode is refused',
      'otp:put',
      const {CommandVerb.otp},
      (it) =>
          it.refused &&
          it.pattern!['operation'] == 'put' &&
          it.pattern!['otp'] == null),
  Expected(
      'a keys: command other than keys:get:keyName: is refused',
      'keys:get:self',
      const {CommandVerb.keys},
      (it) =>
          it.refused &&
          !RegExp(r'^keys:get:[kK][eE][yY][nN][aA][mM][eE]:\S+$')
              .hasMatch(it.command)),
  Expected(
      'a config: operation not in lower case, a name that is not letters, or a '
          'setting that is not true, false or a number is refused',
      'config:set:autoNotify=true=x',
      const {CommandVerb.config},
      (it) =>
          it.refused &&
          !RegExp(r'^config:(block:(show$|(add|remove):)|'
                  r'set:[A-Za-z]+=([tT][rR][uU][eE]|[fF][aA][lL][sS][eE]|\d+)$|'
                  r'(reset|print):[A-Za-z]+$)')
              .hasMatch(it.command)),
  Expected(
      'a ":" in an atSign of a config:block: is refused',
      'config:block:add:@bob @co:lin',
      const {CommandVerb.config},
      (it) => it.refused && (it.pattern!['atSign'] ?? '').contains(':')),
  Expected(
      'an empty stat id, or one that begins 0, is refused',
      'stats:1,0',
      const {CommandVerb.stats},
      (it) =>
          it.refused &&
          it.pattern!['statId']!
              .split(',')
              .any((id) => id.isEmpty || id.startsWith('0'))),

  // What only the parser accepts.
  Expected(
      'an update: with an expect is accepted',
      'update:expect:none:phone@alice v',
      const {CommandVerb.update},
      (it) => it.accepted && it.parser!['expect'] != null),
  Expected(
      'nothing after messageType:text: is read',
      'notify:messageType:text:@bob:mail me',
      const {CommandVerb.notify},
      (it) => it.parser?['messageType'] == 'text'),
  Expected(
      'a key of one character is accepted',
      'notify:@bob:x@alice:v',
      const {
        CommandVerb.updateMeta,
        CommandVerb.notify,
        CommandVerb.lookup,
        CommandVerb.llookup,
      },
      (it) => it.accepted && isOneCharacter(it.parser!['atKey'])),
  Expected(
      '"::" in a notify: key is left to the handler',
      'notify:@bob:a::b@alice',
      const {CommandVerb.notify},
      (it) => it.accepted && it.parser!['atKey']!.contains('::')),
  Expected(
      'an empty clientConfig is accepted, and JSON that does not end "}" is '
          'left to the JSON decoder',
      'from:@alice:clientConfig:{}',
      const {CommandVerb.from},
      (it) =>
          it.accepted &&
          RegExp(r'^\s*\{\}$|[^}]$|^\s')
              .hasMatch(it.parser!['clientConfig'] ?? '')),

  // What the two read as different fields.
  Expected(
      'a word is handed on as the grammar spells it',
      'lookup:bypassCache:TRUE:phone@bob',
      const {},
      (it) =>
          it.readOtherwise &&
          it.pattern!.length == it.parser!.length &&
          it.pattern!.entries
              .every((field) => _spelledBy(it, field.key, field.value))),
  Expected(
      'a key of one character is read with its scope and the words before it',
      'lookup:all:x@bob',
      const {CommandVerb.lookup, CommandVerb.plookup, CommandVerb.llookup},
      (it) =>
          it.readOtherwise &&
          isOneCharacter(withoutPrivateOrLocal(it.parser!['atKey']!))),
  Expected(
      'a notify: value with no owner is read as part of the key',
      'notify:@bob:phone::hello',
      const {CommandVerb.notify},
      (it) =>
          it.readOtherwise &&
          it.pattern!['value'] != null &&
          it.pattern!['atSign'] == null),
  Expected(
      'a recipient whose name ends in "public" or "cached" is only a recipient',
      'delete:@republic:phone@alice',
      const {CommandVerb.delete, CommandVerb.llookup},
      (it) =>
          it.readOtherwise &&
          RegExp(r'(public|cached)$').hasMatch(it.pattern!['forAtSign'] ?? '')),
  Expected(
      'a notify:list filter runs to the end of the command',
      'notify:list:@bob:phone',
      const {CommandVerb.notifyList},
      (it) =>
          it.readOtherwise &&
          it.matchedInPart &&
          it.command.endsWith(':${it.parser!['regex']}')),
  Expected(
      'a namespace that begins with "force" is a namespace',
      'enroll:listns:forcefield',
      const {CommandVerb.enroll},
      (it) =>
          it.readOtherwise &&
          isNamespaceListing(it.parser) &&
          it.pattern!['force'] != null),
  Expected(
      'white space before the JSON of an enroll: is not a namespace',
      'enroll:list: {}',
      const {CommandVerb.enroll},
      (it) =>
          it.readOtherwise &&
          (it.pattern!['listNamespace'] ?? '-').trim().isEmpty),
];

/// Whether the parser's [name] is the pattern's [value], in the grammar's
/// spelling where the grammar gives one.
bool _spelledBy(Difference it, String name, String value) {
  final String? read = it.parser![name];
  if (read == value) return true;
  final bool spelled = spelledFields.contains(name) ||
      name == 'hashingAlgo' && it.verb == CommandVerb.pkam ||
      name == 'otp' && read == 'spp' ||
      name == 'configNew' && it.pattern!['setOperation'] == 'set' ||
      name == 'atKey' && read!.startsWith('privatekey:');
  return spelled && read?.toLowerCase() == value.toLowerCase();
}

/// A difference explained by changing one thing: the command with it changed
/// is read alike by both, or differs in a way of its own that is expected.
class Correction {
  final String rule;

  /// A command the rule explains.
  final String example;

  final RegExp found;
  final String Function(String) corrected;

  Correction(this.rule, this.example, this.found, this.corrected);
}

final List<Correction> corrections = [
  Correction(
      'a number of more than 18 digits is refused',
      'noop:1234567890123456789',
      RegExp(r'(?<!\d)\d{19,}(?!\d)'),
      (_) => '122222222222222222'),
  Correction(
      'a scope word not in lower case is refused',
      'update:PUBLIC:phone@alice v',
      RegExp('(?<=:)(?:public|cached)(?=:)', caseSensitive: false),
      (word) => word.toLowerCase()),
  Correction(
      'a time written with a lower-case t is refused',
      'update:cAt:2026-01-02t03:04:05Z:phone@alice v',
      RegExp(r'(?<=:(?:cAt|uAt|eAt|aAt|dAt|eAtn):\d{4}-\d\d-\d\d)t',
          caseSensitive: false),
      (_) => 'T'),
];

/// The rules that explain how the two read [command], none where they read it
/// alike, or null where no rule does.
List<String>? explain(String command) {
  final CommandVerb verb = CommandVerb.of(command)!;
  final Fields? pattern = byPattern(verb, command);
  final Fields? parser = byParser(command);
  if (sameFields(pattern, parser)) return const [];
  final difference = Difference(verb, command, pattern, parser);
  if (difference.refused) {
    for (final Correction(:rule, :found, :corrected) in corrections) {
      final String changed =
          command.replaceAllMapped(found, (match) => corrected(match[0]!));
      if (changed == command) continue;
      final List<String>? rest = explain(changed);
      if (rest != null && byPattern(verb, changed) != null) {
        return [rule, ...rest];
      }
    }
  }
  for (final Expected candidate in expected) {
    if (candidate.covers(difference)) return [candidate.rule];
  }
  return null;
}

const String time = '2026-01-02T03:04:05Z';

/// What each verb's commands are built from: how many tokens, the text they
/// follow, and the tokens.
const List<(int, String, List<String>)> tokens = [
  (5, 'from:', [':', '@bob', '@', 'v', ' ', 'clientConfig', '{}', '{"a":1}']),
  (5, 'to:', [':', '@bob', '@', 'v', ' ']),
  (4, 'cram:', [':', 'v', ' ', '@', '\r']),
  (
    5,
    'pkam:',
    [
      ':', 'signingAlgo', 'rsa2048', 'hashingAlgo', 'sha256', 'enrollmentId', //
      'v', ' ',
    ]
  ),
  (4, 'pol', [':', 'v']),
  (
    4,
    'update:',
    [
      ':', '@bob', '@', ' ', 'v', 'nc', 'json', 'ttl', '5', 'public', //
      'PUBLIC', 'privatekey', 'at_pkam_publickey', 'ccd', 'TRUE', 'meta', '{',
      '\n',
    ]
  ),
  (
    5,
    'update:expect:none',
    [
      ':', '@bob', ' ', 'v', 'public', 'ttl', '5', 'expect', 'json', //
      'privatekey',
    ]
  ),
  (
    4,
    'update:expect:',
    [
      ':', 'none', '0', '5', '-', ' ', 'v', ':phone@alice v', //
    ]
  ),
  (
    4,
    'update:meta:',
    [
      ':', '@bob', '@', ' ', 'v', 'nc', 'ttl', '5', 'public', 'PUBLIC', 'kk', //
      'ccd', 'true', 'cAt:$time',
    ]
  ),
  (
    4,
    'delete:',
    [
      ':', '@bob', '@', ' ', 'v', 'nc', 'force', 'priority', 'low', 'public', //
      'cached', 'PUBLIC', 'CACHED', 'privatekey', 'at_secret', 'dAt:$time',
      '@republic',
    ]
  ),
  (
    4,
    'llookup:',
    [
      ':', '@bob', '@', ' ', 'v', 'public', 'PUBLIC', 'CACHED', 'kk', 'meta', //
      'all', 'cached', 'private', '@uncached', '\r',
    ]
  ),
  (
    4,
    'lookup:',
    [
      ':', '@bob', '@', ' ', 'v', 'all', 'kk', 'meta', 'bypassCache', 'true', //
      'cached', 'public', 'PUBLIC', 'local',
    ]
  ),
  (
    4,
    'plookup:',
    [
      ':', '@bob', '@', ' ', 'v', 'all', 'kk', 'meta', 'bypassCache', 'true', //
      'public',
    ]
  ),
  (
    5,
    'scan',
    [
      ':', '@bob', '@', ' ', 'v', 'showHidden', 'true', 'cl', 'page', '5', //
      'scan',
    ]
  ),
  (5, 'notify:', [':', '@bob', '@', ' ', 'v', 'public', 'kk', 'update', 'eph']),
  (
    5,
    'notify:@bob:',
    [
      ':', '@', 'al', 'kk', ' ', 'public', 'cached', 'v', '\r', 'PUBLIC', //
    ]
  ),
  (
    4,
    'notify:messageType:text',
    [
      ':', '@bob', '@', ' ', 'v', 'ttl', '5', '\r', '\u2028', '::', //
    ]
  ),
  (
    4,
    'notify:id:1',
    [
      ':', '@bob', 'update', 'messageType', 'key', 'text', 'priority', 'low', //
      'strategy', 'latest', 'latestN', '5', 'notifier', 'kk',
    ]
  ),
  (5, 'notify:list', [':', '2026-01-02', '2026-1', '-', 'v', ' ', '5', '@']),
  (5, 'notify:status:', [':', 'v', ' ', '-', '@bob']),
  (5, 'notify:fetch:', [':', 'v', ' ', '-', '@bob']),
  (5, 'notify:remove:', [':', 'v', ' ', '-', '@bob']),
  (
    5,
    'monitor',
    [
      ':', 'strict', 'selfNotifications', 'multiplexed', '5', ' ', 'v', //
    ]
  ),
  (
    5,
    'sync:from',
    [
      ':', 'from', '-1', '5', 'limit', 'skipDeletesUntil', 'v', ' ', '-', //
    ]
  ),
  (4, 'batch:', [':', 'v', ' ', '[1]', '[', ']', '{}']),
  (
    5,
    'enroll:',
    [
      ':', 'request', 'list', 'listns', 'force', '{}', 'v', ' ', 'REVOKE', //
    ]
  ),
  (
    5,
    'otp:',
    [
      ':', 'get', 'put', 'list', 'delete', 'spp', 'abcdef', 'v', 'ttl', '5', //
      ' ',
    ]
  ),
  (
    5,
    'keys:',
    [
      ':', 'put', 'get', 'public', 'namespace', 'keyName', 'v', ' ', '-', //
    ]
  ),
  (
    4,
    'config:',
    [
      ':', '@bob', '@', ' ', 'v', 'block', 'add', 'show', 'set', 'print',
      '=', //
      'autoNotify', 'TRUE', '5',
    ]
  ),
  (5, 'stats', [':', '3', '15', ',', '0', 'v', ' ', '1']),
  (4, 'info', [':', 'v', ' ', 'brief', 'mtls', 'mtlsbrief', 'BRIEF']),
  (5, 'noop:', [':', '5', ' ', 'v', '-']),
];

Iterable<String> builtFromTokens() sync* {
  Iterable<String> extend(String text, int left, List<String> with_) sync* {
    yield text;
    if (left == 0) return;
    for (final String token in with_) {
      yield* extend('$text$token', left - 1, with_);
    }
  }

  for (final (int length, String beginning, List<String> with_) in tokens) {
    yield* extend(beginning, length, with_);
  }
}

const List<List<String>> metadata = [
  [':ttl:5', ':ttl:-1', ':TTL:5'],
  [':ttb:5', ':ttb:-1'],
  [':ttr:5', ':ttr:-1', ':ttr:-2'],
  [':ccd:true', ':ccd:FALSE'],
  [':cAt:$time', ':cAt:2026-01-02t03:04:05Z'],
  [':uAt:2026-01-02T03:04:05.123Z', ':uAt:2026-01-02'],
  [':eAt:$time'],
  [':aAt:$time'],
  [':dataSignature:aGk='],
  [':sharedKeyStatus:x'],
  [':isBinary:false'],
  [':isEncrypted:true'],
  [':sharedKeyEnc:a/b+c='],
  [':pubKeyCS:x'],
  [':pubKeyHash:x'],
  [':hashingAlgo:SHA256'],
  [':encoding:base64'],
  [':encKeyName:x.y'],
  [':encAlgo:AES/CTR'],
  [':ivNonce:null'],
  [':skeEncKeyName:x'],
  [':skeEncAlgo:x'],
  [':immutable:true'],
  [':appMetadata:{x,y}'],
];

/// Each element of a verb alone with each of its texts, and every two in both
/// orders, between how the command begins and each way it ends.
const List<(String, List<List<String>>, List<String>)> elements = [
  (
    'update',
    [
      [':nc'],
      [':expect:none', ':Expect:None', ':expect:0', ':expect:7', ':expect:07'],
      ...metadata,
      [':public', ':@bob']
    ],
    [':phone.wavi@alice v', ':phone v', ':privatekey:at_pkam_publickey v']
  ),
  ('update:meta:phone.wavi@alice', metadata, ['']),
  (
    'update:meta',
    [
      [':nc'],
      [':public', ':@bob'],
      [':ttl:5']
    ],
    [':phone.wavi@alice', ':phone.wavi@alice:ttl:5']
  ),
  (
    'delete',
    [
      [':dAt:$time'],
      [':nc'],
      [':force', ':FORCE'],
      [':priority:low', ':priority:medium', ':priority:High'],
      [':cached'],
      [':public', ':@bob'],
    ],
    [':phone.wavi@alice', ':phone', ':privatekey:at_secret']
  ),
  (
    'llookup',
    [
      [':meta', ':All'],
      [':cached'],
      [':public', ':@bob']
    ],
    [':phone.wavi@alice', ':private:blocklist@alice']
  ),
  (
    'lookup:',
    [
      ['bypassCache:true:', 'bypassCache:FALSE:'],
      ['meta:', 'ALL:'],
      ['cached:'],
      ['public:', '@alice:', 'private:', 'Local:'],
    ],
    ['phone.wavi@bob']
  ),
  (
    'plookup:',
    [
      ['bypassCache:true:', 'bypassCache:False:'],
      ['meta:', 'all:']
    ],
    ['phone.wavi@bob']
  ),
  (
    'scan',
    [
      [':cl'],
      [':showhidden:true', ':showHidden:False'],
      [':@bob'],
      [':page:2'],
    ],
    ['', ' .wavi']
  ),
  (
    'notify',
    [
      [':id:a-1', ':id:abcdefghijklmnopqrstuvwxyz-0123456789'],
      [':update', ':DELETE'],
      [':messageType:key', ':messageType:Text'],
      [':priority:low', ':priority:medium', ':priority:high'],
      [':strategy:all', ':strategy:latest'],
      [':latestN:3'],
      [':notifier:SYSTEM', ':notifier:@x'],
      [':ttln:5'],
      [':eAtn:$time'],
      [':eph'],
      ...metadata,
    ],
    [
      ':@bob:phone.wavi@alice:v',
      ':@bob:phone.wavi',
      ':@bob:cached:public:phone@alice',
      ':public:phone@alice',
    ]
  ),
  (
    'notify:list',
    [
      [':2026-01-02'],
      [':2026-12-31']
    ],
    ['', ':a:b']
  ),
  (
    'monitor',
    [
      [':strict'],
      [':SelfNotifications'],
      [':multiplexed'],
      [':5']
    ],
    ['', ' .wavi', ' a:b c']
  ),
  (
    'sync:from:',
    [
      ['5', '-1'],
      [':limit:3'],
      [':skipDeletesUntil:4']
    ],
    ['', ':.wavi', ':a:b c']
  ),
  (
    'pkam:',
    [
      [
        'signingAlgo:ecc_secp256r1:',
        'signingAlgo:RSA2048:',
        'signingAlgo:mldsa65:',
      ],
      ['hashingAlgo:sha256:', 'hashingAlgo:SHA512:'],
      ['enrollmentId:4a-b:'],
    ],
    ['aGk=']
  ),
  (
    'enroll:',
    [
      [
        'request',
        'approve',
        'deny',
        'revoke',
        'listns',
        'infons',
        'list',
        'fetch',
        'unrevoke',
        'delete',
        'update',
        'link',
      ],
      [':force', ':FORCE'],
    ],
    ['', ':{"a":1}', '{"a":1}', ':wavi', ':forced']
  ),
  (
    'otp:',
    [
      ['get', 'put:abc123', 'put', 'list', 'delete:abc123', 'delete:Spp'],
    ],
    ['', ':ttl:5']
  ),
  (
    'config:',
    [
      [
        'block:show',
        'block:add:@bob',
        'block:remove:@bob @colin',
        'set:autoNotify=true',
        'set:autoNotify=yes',
        'reset:autoNotify',
        'print:autoNotify',
        'set:x=5',
      ],
    ],
    ['']
  ),
];

Iterable<String> builtFromElements() sync* {
  for (final (beginning, pieces, endings) in elements) {
    for (final String ending in endings) {
      yield '$beginning$ending';
      for (final List<String> piece in pieces) {
        for (final String text in piece) {
          yield '$beginning$text$ending';
        }
        for (final List<String> next in pieces) {
          yield '$beginning${piece.first}${next.first}$ending';
        }
      }
    }
  }
  for (final String number in [
    '999999999999999999', '1234567890123456789', '0000000000000000005', //
  ]) {
    yield* [
      'update:expect:$number:phone@alice v',
      'update:ttl:$number:phone@alice v',
      'update:ttb:$number:phone@alice v',
      'update:ttr:$number:phone@alice v',
      'update:meta:phone@alice:ttl:$number',
      'notify:latestN:$number:@bob:phone@alice',
      'notify:ttln:$number:@bob:phone@alice',
      'scan:page:$number',
      'sync:from:$number',
      'sync:from:5:limit:$number',
      'sync:from:5:skipDeletesUntil:$number',
      'monitor:$number',
      'noop:$number',
      'otp:get:ttl:$number',
      'stats:$number',
      'stats:1,$number',
      'config:set:inboundMaxLimit=$number',
    ];
  }
  for (final String space in ['\u000b', '\u0085', '\u00a0', '\ufeff']) {
    yield* [
      'update:json:$space{"a":1}',
      'batch:$space[1]',
      'enroll:request$space{"a":1}',
    ];
  }
  yield* ['config:block:add:@bob @co:lin', 'config:block:remove:@bob @colin:'];
}

/// What a damaged command has put into it.
const List<String> fragments = [
  ':', '@', ' ', ',', '::', '{', '}', '{}', '=', '0', '5', '-1', 'x', '\t', //
  '\r', '\u2028', 'é', ':@bob', '@alice', 'public:', 'PUBLIC:', 'cached:',
  'CACHED:', 'private:', ':ttl:-5', ':ttr:-1', 'nc:', ':force', 'json:',
  'meta:', 'all:', 'privatekey:', 'at_secret', ':limit:3', 'scan', ':cl',
  ':eph', 'update:', ':expect:0', 'none', 'messageType:text:', 'spp', 'list', 'get', ':keyName:',
  '2026-01-02', '1234567890123456789',
];

/// [count] commands made by changing [commands] in one to three places.
Iterable<String> damaged(List<String> commands, int count) sync* {
  final random = Random(20260102);
  for (int i = 0; i < count; i++) {
    String text = commands[random.nextInt(commands.length)];
    for (int left = 1 + random.nextInt(3); left > 0; left--) {
      text = _damage(text, random);
    }
    yield text;
  }
}

String _damage(String text, Random random) {
  final int from = random.nextInt(text.length + 1);
  final int to = min(text.length, from + 1 + random.nextInt(6));
  final String before = text.substring(0, from);
  return switch (random.nextInt(5)) {
    0 => before + text.substring(to),
    1 => before +
        fragments[random.nextInt(fragments.length)] +
        text.substring(from),
    2 => text.substring(0, to) + text.substring(from),
    3 => before + text.substring(from, to).toUpperCase() + text.substring(to),
    _ => before,
  };
}

/// Every string literal in this package's tests, adjacent ones joined and each
/// interpolation replaced by an atSign.
Iterable<String> literalsInTests() sync* {
  final literal =
      RegExp(r"""r?'(?:\\.|[^'\\\n])*'|r?"(?:\\.|[^"\\\n])*" """.trimRight());
  final adjacent =
      RegExp('(?:${literal.pattern})(?:\\s*(?:${literal.pattern}))*');
  final interpolation = RegExp(r'\$\{[^{}]*\}|\$\w+');
  final files = Directory('test')
      .listSync()
      .whereType<File>()
      .where((file) => file.path.endsWith('_test.dart'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final File file in files) {
    for (final match in adjacent.allMatches(file.readAsStringSync())) {
      yield literal.allMatches(match[0]!).map((part) {
        final String text = part[0]!;
        return text.startsWith('r')
            ? text.substring(2, text.length - 1)
            : text
                .substring(1, text.length - 1)
                .replaceAll(interpolation, '@alice')
                .replaceAllMapped(RegExp(r'\\(.)'), _unescaped);
      }).join();
    }
  }
}

String _unescaped(Match escape) =>
    const {'n': '\n', 'r': '\r', 't': '\t'}[escape[1]] ?? escape[1]!;

/// Compares the two readings of each of [commands] some verb takes, failing on
/// any difference no rule explains.
void compare(String corpus, Iterable<String> commands, {required int atLeast}) {
  int compared = 0;
  int readAlike = 0;
  int refusedByBoth = 0;
  final Map<String, int> explained = {};
  final List<String> unexplained = [];
  for (final String command in commands.toSet()) {
    final CommandVerb? verb = CommandVerb.of(command);
    if (verb == null) continue;
    compared++;
    final List<String>? rules = explain(command);
    if (rules == null) {
      unexplained.add(
          '${Difference(verb, command, byPattern(verb, command), byParser(command))}');
    } else if (rules.isNotEmpty) {
      explained.update(rules.first, (count) => count + 1, ifAbsent: () => 1);
    } else if (byParser(command) != null) {
      readAlike++;
    } else {
      refusedByBoth++;
    }
  }
  print('$corpus: $compared compared, $readAlike read alike, $refusedByBoth '
      'refused by both, ${explained.values.fold(0, (a, b) => a + b)} differ '
      'by a rule, ${unexplained.length} unexplained');
  explained.forEach((rule, count) => printOnFailure('  $count  $rule'));
  expect(compared, greaterThanOrEqualTo(atLeast));
  expect(readAlike, greaterThan(compared ~/ 100));
  expect(unexplained.take(10), isEmpty, reason: '${unexplained.length} in all');
}

void main() {
  test('Given every verb, then the parser and its pattern name the same fields',
      () {
    expect(specifications.keys.toSet(), CommandVerb.values.toSet());
    for (final MapEntry(key: verb, value: specification)
        in specifications.entries) {
      final groups = {
        for (final match
            in RegExp(r'\(\?<(\w+)>').allMatches(specification.syntax()))
          match[1]!
      };
      expect(verb.fieldNames.toSet(),
          groups
              .difference(groupsThatAreNotFields[verb] ?? const {})
              .union(fieldsThatAreNotGroups[verb] ?? const {}),
          reason: verb.name);
    }
  });

  for (final (rule, example) in [
    for (final it in expected) (it.rule, it.example),
    for (final it in corrections) (it.rule, it.example),
  ]) {
    test('Given ${jsonEncode(example)}, then the two differ, as $rule',
        () => expect(explain(example), [rule]));
  }

  test(
      'Given the commands in this package\'s tests, '
      'then the parser reads each as its pattern does, or differs by a rule',
      () => compare('in the tests', literalsInTests(), atLeast: 500));

  test(
      'Given commands built from the elements of each verb, '
      'then the parser reads each as its pattern does, or differs by a rule',
      () => compare('elements', builtFromElements(), atLeast: 5000));

  test(
      'Given every short sequence of a verb\'s tokens, '
      'then the parser reads each as its pattern does, or differs by a rule',
      () => compare('tokens', builtFromTokens(), atLeast: 500000));

  test(
      'Given well-formed commands changed in one to three places, '
      'then the parser reads each as its pattern does, or differs by a rule',
      () {
    final whole = [
      for (final command in builtFromElements().toSet())
        if (byParser(command) != null) command
    ];
    compare('damaged', damaged(whole, 200000), atLeast: 100000);
  });
}
