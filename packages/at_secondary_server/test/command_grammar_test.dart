import 'dart:convert';

import 'package:at_secondary/src/verb/syntax/characters.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:test/test.dart';

import 'command_parser_differential_test.dart' as generated;
import 'command_parser_test.dart' as examples;

// The rules of docs/command-grammar.abnf as regular expressions, in its order
// and under its names.
//
// NOTE: write these from the grammar, never from the parser: the two are
// compared to find where the parser departs from it.

/// [text], its letters in either case: `"text"`.
String word(String text) => text.replaceAllMapped(RegExp('[A-Za-z]'),
    (letter) => '[${letter[0]!.toLowerCase()}${letter[0]!.toUpperCase()}]');

String words(List<String> texts) => '(?:${texts.map(word).join('|')})';

/// `[ rule ]`.
String optional(String rule) => '(?:$rule)?';

/// [rule], whose text is the field [name].
String field(String name, String rule) => '(?<$name>$rule)';

/// [rule], whose text is the field [name] as [spellings] has it.
String spelt(String name, String rule) => '(?<$spellingMark$name>$rule)';

/// [rule], which sets the field [name] to its text in [fixedTexts].
String sets(String name, String rule) => '$rule(?<$name>)';

const String spellingMark = r'$';

/// Every quoted word that is a field "as spelt here", under its lower case.
final Map<String, String> spellings = {
  for (final text in [
    'true', 'false', 'ecc_secp256r1', 'rsa2048', 'mldsa65', 'sha256', //
    'sha512', 'privatekey:at_pkam_publickey', 'force', 'low', 'medium', 'high',
    'privatekey:at_secret', 'meta', 'all', 'update', 'delete', 'text', 'key',
    'latest', 'eph', 'strict', 'selfNotifications', 'multiplexed', 'spp',
    'none',
  ])
    text.toLowerCase(): text
};

const Map<String, String> fixedTexts = {
  'isPublic': 'true',
  'isCached': 'true',
  'noCommit': '',
  'commitLog': '',
};

const String plainChars =
    r'\x00-\x08\x0E-\x1F\x21-\x2B\x2D-\x39\x3B-\x3F\x41-\x7A\x7C-\x9F'
    r'\xA1-\u167F\u1681-\u1FFF\u200B-\u2027\u202A-\u202E\u2030-\u205E'
    r'\u2060-\u2FFF\u3001-\uFEFE\uFF00-\u{10FFFF}';
const String blanks =
    r'\x09\x0B-\x0C\x20\xA0\u1680\u2000-\u200A\u202F\u205F\u3000\uFEFF';
const String partChar = '[$plainChars,{]';
const String visible = '[$plainChars,{:@]';
const String any = '[$plainChars,{:@$blanks]';
const String wordChar = '[A-Za-z0-9_]';
const String idChar = '[A-Za-z0-9_-]';

final String boolean = words(['true', 'false']);
const String number = '[0-9]{1,18}';
const String timestamp = '[0-9]{4}-[0-9]{2}-[0-9]{2}T'
    r'[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?[Zz]';

const String jsonObject = r'[\x20\x09]*\{' '$any*';
const String jsonArray = r'[\x20\x09]*\[' '$any*';

const String atsignName = '$partChar+';
final String owner = '@${field('atSign', atsignName)}';
final String recipient = '@${field('forAtSign', atsignName)}';
final String sender = field('atSign', '@?$atsignName');

final String scope = ':(?:${field('publicScope', 'public')}|$recipient)';
final String storedScope = ':(?:${sets('isPublic', 'public')}|$recipient)';
final String cached = sets('isCached', ':cached');

final String key = field('atKey', '$partChar+');
final String notifyKey = field(
    'atKey',
    r'[\x00-\x39\x3B-\x3F\x41-\u{10FFFF}]'
        r'[\x00-\x3F\x41-\u{10FFFF}]*');
final String readKey =
    field('atKey', '${optional(words(['private:', 'local:']))}$partChar+');
final String lookupKey = field(
    'atKey',
    '(?:cached:)?'
        '(?:public:|${words(['private:', 'local:'])}|@$atsignName:)?'
        '$partChar+');

final String value = field('value', '$any+');

/// `[ ":name:" rule ]`.
String element(String name, String rule) => optional('${word(':$name:')}$rule');

const String tagText = '$partChar+';

final String metadata = [
  element('ttl', field('ttl', number)),
  element('ttb', field('ttb', number)),
  element('ttr', field('ttr', '(?:-1|$number)')),
  element('ccd', spelt('ccd', boolean)),
  element('cAt', field('createdAt', timestamp)),
  element('uAt', field('updatedAt', timestamp)),
  element('eAt', field('expiresAt', timestamp)),
  element('aAt', field('availableAt', timestamp)),
  element('dataSignature', field('dataSignature', tagText)),
  element('sharedKeyStatus', field('sharedKeyStatus', tagText)),
  element('isBinary', spelt('isBinary', boolean)),
  element('isEncrypted', spelt('isEncrypted', boolean)),
  element('sharedKeyEnc', field('sharedKeyEnc', tagText)),
  element('pubKeyCS', field('pubKeyCS', tagText)),
  element('pubKeyHash', field('pubKeyHash', tagText)),
  element('hashingAlgo', field('hashingAlgo', tagText)),
  element('encoding', field('encoding', tagText)),
  element('encKeyName', field('encKeyName', tagText)),
  element('encAlgo', field('encAlgo', tagText)),
  element('ivNonce', field('ivNonce', tagText)),
  element('skeEncKeyName', field('skeEncKeyName', tagText)),
  element('skeEncAlgo', field('skeEncAlgo', tagText)),
  element('immutable', spelt('immutable', boolean)),
  element('appMetadata', field('appMetadata', tagText)),
].join();

final String from =
    'from:$sender${element('clientConfig', field('clientConfig', jsonObject))}';

final String to = 'to:$sender';

final String cram = 'cram:${field('digest', '$any+')}';

final String signingAlgo =
    spelt('signingAlgo', words(['ecc_secp256r1', 'rsa2048', 'mldsa65']));
final String hashingAlgo = spelt('hashingAlgo', words(['sha256', 'sha512']));
final String enrollmentId = field('enrollmentId', '$partChar+');
final String pkam = 'pkam:${optional('${word('signingAlgo:')}$signingAlgo:')}'
    '${optional('${word('hashingAlgo:')}$hashingAlgo:')}'
    '${optional('${word('enrollmentId:')}$enrollmentId:')}'
    '${field('signature', '$partChar+')}';

const String pol = 'pol';

final String nc = sets('noCommit', word(':nc'));

final String pkamKey = spelt('atKey', word('privatekey:at_pkam_publickey'));
final String updateKey = '(?:${optional(scope)}:$key$owner|:$pkamKey)';
const String version = '(?:0|[1-9][0-9]{0,14})';
final String expected =
    '(?:${spelt('expect', word('none'))}|${field('expect', version)})';
final String update = 'update${optional(nc)}'
    '(?:${word(':json:')}${field('json', jsonObject)}'
    '|$metadata$updateKey $value'
    '|${word(':expect:')}$expected$metadata${optional(scope)}:$key$owner '
    '$value)';

final String updateMeta =
    'update:meta${optional(nc)}${optional(scope)}:$key$owner$metadata';

final String force = spelt('force', word('force'));
final String priority = spelt('priority', words(['low', 'medium', 'high']));
final String cramKey = spelt('atKey', word('privatekey:at_secret'));
final String delete = 'delete${element('dAt', field('deletedAt', timestamp))}'
    '${optional(nc)}${optional(':$force')}${element('priority', priority)}'
    '${optional(cached)}'
    '(?:${optional(storedScope)}:$key${optional(owner)}|:$cramKey)';

final String detail = spelt('operation', words(['meta', 'all']));
final String llookup = 'llookup${optional(':$detail')}${optional(cached)}'
    '${optional(storedScope)}:$readKey$owner';

final String bypassCache = spelt('bypassCache', boolean);
final String bypassCacheAndDetail =
    '${optional('${word('bypassCache:')}$bypassCache:')}'
    '${optional('$detail:')}';
final String lookup = 'lookup:$bypassCacheAndDetail$lookupKey$owner';
final String plookup = 'plookup:$bypassCacheAndDetail$key$owner';

final String scan = 'scan${optional(sets('commitLog', word(':cl')))}'
    '${element('showhidden', spelt('showhidden', boolean))}'
    '${optional(':${field('forAtSign', '@$atsignName')}')}'
    '${element('page', field('page', number))}'
    '${optional(' ${field('regex', '$visible+')}')}';

final String syncRegex =
    field('regex', '(?!${words(['limit:', 'skipDeletesUntil:'])})$any+');
final String syncFrom =
    'sync:from:${field('from_commit_seq', '(?:-1|$number)')}'
    '${element('limit', field('limit', number))}'
    '${element('skipDeletesUntil', field('skipDeletesUntil', number))}'
    '${optional(':$syncRegex')}';

final String batch = 'batch:${field('json', jsonArray)}';

final String operation = spelt('operation', words(['update', 'delete']));
final String notifyText = '${word(':messageType:')}'
    '${spelt('messageType', word('text'))}:'
    r'[\x00-\u{10FFFF}]*';
final String notifyRecord = [
  element('messageType', spelt('messageType', word('key'))),
  element('priority', priority),
  element('strategy', spelt('strategy', words(['all', 'latest']))),
  element('latestN', field('latestN', number)),
  element('notifier', field('notifier', '(?:$partChar|@)+')),
  element('ttln', field('ttln', number)),
  element('eAtn', field('notificationExpiresAt', timestamp)),
  optional(':${spelt('ephemeral', word('eph'))}'),
  metadata,
  ':$recipient:$notifyKey${optional('$owner${optional(':$value')}')}',
].join();
final String notify = 'notify${element('id', field('id', '$idChar{1,36}'))}'
    '${optional(':$operation')}(?:$notifyText|$notifyRecord)';

const String date = '[0-9]{4}-[01][0-9]-[0-3][0-9]';
final String toDate = ':${field('toDate', date)}';
final String notifyList = 'notify:list'
    '${optional(':${field('fromDate', date)}${optional(toDate)}')}'
    '${optional(':${field('regex', '(?![0-9]{4}-)$any+')}')}';

final String notificationId = field('notificationId', '$idChar+');
final String notifyStatus = 'notify:status:$notificationId';
final String notifyFetch = 'notify:fetch:$notificationId';
final String notifyRemove = 'notify:remove:${field('id', '$idChar+')}';

final String monitor =
    'monitor${optional(':${spelt('strict', word('strict'))}')}'
    '${optional(':${spelt('selfNotifications', word('selfNotifications'))}')}'
    '${optional(':${spelt('multiplexed', word('multiplexed'))}')}'
    '${optional(':${field('epochMillis', number)}')}'
    '${optional(' ${field('regex', '$any+')}')}';

final String listOp = field('operation', 'listns|infons');
final String listNamespace = field('listNamespace', '[$plainChars,@$blanks]+');
final String enrollOp = field(
    'operation',
    'request|approve|deny|revoke|unrevoke|list|fetch'
        '|delete|update|link');
final String enrollParams = field('enrollParams', jsonObject);
final String enroll = 'enroll:(?:$listOp:$listNamespace'
    '|$enrollOp${optional(':$force')}${optional(':?$enrollParams')})';

final String passcode = field('otp', '$wordChar{6,}');
final String otpTtl = element('ttl', field('ttl', number));
final String otp = 'otp:(?:${field('operation', 'get')}$otpTtl'
    '|${field('operation', 'put')}:$passcode$otpTtl'
    '|${field('operation', 'list')}'
    '|${field('operation', 'delete')}:'
    '(?:${spelt('otp', word('spp'))}|$passcode))';

final String keys = 'keys:${field('operation', 'get')}${word(':keyName:')}'
    '${field('keyName', '$visible+')}';

const String configName = '[A-Za-z]+';
final String newConfig = '${field('configNew', '$configName=')}'
    '(?:${spelt('configNew', boolean)}|${field('configNew', number)})';
final String config = 'config:(?:block:${field('operation', 'show')}'
    '|block:${field('operation', 'add|remove')}:'
    '${field('atSign', '@$atsignName(?: @$atsignName)*')}'
    '|${field('setOperation', 'set')}:$newConfig'
    '|${field('setOperation', 'reset|print')}:'
    '${field('configNew', configName)})';

const String statId = '[1-9][0-9]{0,17}';
final String stats = 'stats${optional(':(?:'
    '${field('statId', '3|15')}:${field('regex', '$any+')}'
    '|${field('statId', '$statId(?:,$statId)*')})')}';

const String info = 'info(?::brief|:mtlsbrief|:mtls)?';

final String noop = 'noop:${field('delayMillis', number)}';

/// The rule of each verb, reading a whole command.
final Map<CommandVerb, RegExp> rules = {
  CommandVerb.from: from,
  CommandVerb.to: to,
  CommandVerb.cram: cram,
  CommandVerb.pkam: pkam,
  CommandVerb.pol: pol,
  CommandVerb.update: update,
  CommandVerb.updateMeta: updateMeta,
  CommandVerb.delete: delete,
  CommandVerb.lookup: lookup,
  CommandVerb.plookup: plookup,
  CommandVerb.llookup: llookup,
  CommandVerb.scan: scan,
  CommandVerb.notify: notify,
  CommandVerb.notifyList: notifyList,
  CommandVerb.notifyStatus: notifyStatus,
  CommandVerb.notifyFetch: notifyFetch,
  CommandVerb.notifyRemove: notifyRemove,
  CommandVerb.monitor: monitor,
  CommandVerb.syncFrom: syncFrom,
  CommandVerb.batch: batch,
  CommandVerb.enroll: enroll,
  CommandVerb.otp: otp,
  CommandVerb.keys: keys,
  CommandVerb.config: config,
  CommandVerb.stats: stats,
  CommandVerb.info: info,
  CommandVerb.noop: noop,
}.map((verb, rule) => MapEntry(verb, wholeCommand(rule)));

/// [rule] from the start of a command to its end, each group numbered because
/// a field can be in more than one of a rule's choices.
RegExp wholeCommand(String rule) {
  int count = 0;
  final String numbered = rule.replaceAllMapped(
      RegExp(r'\(\?<([\w$]+)>'), (group) => '(?<${group[1]}\$${count++}>');
  return RegExp('^(?:$numbered)\$', unicode: true);
}

/// The fields of a command [match] is of. The parts of a field that is in more
/// than one group come in order.
Map<String, String> fieldsOf(RegExpMatch match) {
  final Map<String, String> fields = {};
  for (final String group in match.groupNames) {
    final String? text = match.namedGroup(group);
    if (text == null) continue;
    final bool isSpelt = group.startsWith(spellingMark);
    final String name =
        group.substring(isSpelt ? 1 : 0, group.lastIndexOf(r'$'));
    final String part =
        isSpelt ? spellings[text.toLowerCase()]! : fixedTexts[name] ?? text;
    fields[name] = (fields[name] ?? '') + part;
  }
  return fields;
}

/// Each way the grammar reads [command]: its verb, and the fields it sends.
List<(CommandVerb, Map<String, String>)> readings(String command) => [
      for (final MapEntry(key: verb, value: rule) in rules.entries)
        if (rule.firstMatch(command) case final RegExpMatch match)
          (verb, fieldsOf(match)),
    ];

/// How the parser departs from the grammar on [command], or null.
String? departure(String command,
    List<(CommandVerb, Map<String, String>)> grammar, ParsedCommand parsed) {
  final Map<String, String>? fields = generated.byParser(command);
  final bool alike = switch (grammar) {
    [] => fields == null,
    [(final verb, final sent)] =>
      parsed.verb == verb && generated.sameFields(fields, sent),
    _ => false,
  };
  if (alike) return null;
  return '${jsonEncode(command)}: the grammar reads $grammar, '
      'the parser ${parsed.verb} $fields';
}

/// Expects the parser to read each of [commands] as the grammar does, at least
/// [allowed] of them being commands the grammar allows and [refused] not.
void expectReadAsTheGrammarDoes(Iterable<String> commands,
    {required int allowed, required int refused}) {
  int allowedCount = 0;
  int refusedCount = 0;
  final List<String> departures = [];
  for (final String command in commands.toSet()) {
    final grammar = readings(command);
    grammar.isEmpty ? refusedCount++ : allowedCount++;
    final String? found = departure(command, grammar, parseCommand(command));
    if (found != null) departures.add(found);
  }
  print('$allowedCount allowed, $refusedCount refused');
  expect(departures.take(10), isEmpty, reason: '${departures.length} in all');
  expect(allowedCount, greaterThanOrEqualTo(allowed));
  expect(refusedCount, greaterThanOrEqualTo(refused));
}

/// Every UTF-16 code unit [rule] allows.
Set<int> unitsOf(CharacterRule rule) => {
      for (int unit = 0; unit <= 0xffff; unit++)
        if (rule(unit)) unit
    };

void main() {
  test('Given every verb, then the grammar has a rule for it',
      () => expect(rules.keys.toSet(), CommandVerb.values.toSet()));

  test(
      'Given every UTF-16 code unit, '
      'then the blank ones are those the grammar lists', () {
    expect(unitsOf(isBlank), {
      0x09, 0x0b, 0x0c, 0x20, 0xa0, 0x1680, //
      0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007,
      0x2008, 0x2009, 0x200a, 0x202f, 0x205f, 0x3000, 0xfeff,
    });
  });

  test(
      'Given every UTF-16 code unit, '
      'then the line terminators are LF, CR, U+2028 and U+2029',
      () => expect(unitsOf(isLineTerminator), {0x0a, 0x0d, 0x2028, 0x2029}));

  group('Given the grammar written as expressions', () {
    test(
        'when every example command is read, '
        'then the parser reads each as the grammar does', () {
      expectReadAsTheGrammarDoes([
        for (final commands in examples.accepted.values) ...commands.keys,
        for (final commands in examples.refused.values) ...commands,
      ], allowed: 100, refused: 200);
    });

    test(
        'when every command in this package\'s tests is read, '
        'then the parser reads each as the grammar does', () {
      expectReadAsTheGrammarDoes(generated.literalsInTests(),
          allowed: 300, refused: 300);
    });

    test(
        'when every command built from the elements of a verb is read, '
        'then the parser reads each as the grammar does', () {
      expectReadAsTheGrammarDoes(generated.builtFromElements(),
          allowed: 3000, refused: 4000);
    });

    test(
        'when every short sequence of a verb\'s tokens is read, '
        'then the parser reads each as the grammar does', () {
      expectReadAsTheGrammarDoes(generated.builtFromTokens(),
          allowed: 100000, refused: 1000000);
    });

    test(
        'when well-formed commands changed in one to three places are read, '
        'then the parser reads each as the grammar does', () {
      final List<String> wellFormed = [
        for (final command in generated.builtFromElements().toSet())
          if (readings(command).isNotEmpty) command
      ];
      expectReadAsTheGrammarDoes(generated.damaged(wellFormed, 200000),
          allowed: 10000, refused: 50000);
    });
  });
}
