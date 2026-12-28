import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_secondary/src/verb/syntax/command_reader.dart';
import 'package:test/test.dart';

String letters(int count) => 'k' * count;

/// A command of each shape whose length has no bound in the grammar, given how
/// many characters or parts to put there.
final Map<String, String Function(int)> shapes = {
  'from: a sender': (n) => 'from:@${letters(n)}',
  'from: blanks before a clientConfig': (n) =>
      'from:@alice:clientConfig:${' ' * n}{}',
  'to: a sender': (n) => 'to:@${letters(n)}',
  'cram: a digest': (n) => 'cram:${letters(n)}',
  'pkam: an enrollment id': (n) => 'pkam:enrollmentId:${letters(n)}:SIG',
  'pkam: a signature': (n) => 'pkam:${letters(n)}',
  'update: a key': (n) => 'update:${letters(n)}@alice v',
  'update: a key with no value': (n) => 'update:${letters(n)}@alice',
  'update: a recipient': (n) => 'update:@${letters(n)}:phone@alice v',
  'update: an owner': (n) => 'update:phone@${letters(n)} v',
  'update: a metadata text': (n) =>
      'update:dataSignature:${letters(n)}:phone@alice v',
  'update: the fraction of a second': (n) =>
      'update:cAt:2026-01-02T03:04:05.${'1' * n}Z:phone@alice v',
  'update: a key of colons': (n) => 'update${':' * n}',
  'update: elements over and over': (n) => 'update${':ttl:5' * n}:phone v',
  'update:meta: a key': (n) => 'update:meta:${letters(n)}@alice',
  'delete: a key': (n) => 'delete:${letters(n)}',
  'llookup: a key': (n) => 'llookup:${letters(n)}@alice',
  'llookup: a key with no owner': (n) => 'llookup:${letters(n)}',
  'lookup: a key': (n) => 'lookup:all:cached:public:${letters(n)}@bob',
  'lookup: a key with no owner': (n) => 'lookup:${letters(n)}',
  'plookup: a key': (n) => 'plookup:${letters(n)}@bob',
  'scan a regex': (n) => 'scan ${letters(n)}',
  'scan: the word scan over and over': (n) => 'scan:${'scan' * n}',
  'notify: a key': (n) => 'notify:@bob:${letters(n)}@alice:v',
  'notify: a key of colons with no owner': (n) => 'notify:@bob:a${':' * n}',
  'notify: a notifier': (n) => 'notify:notifier:${letters(n)}:@bob:phone@alice',
  'notify: an id': (n) => 'notify:id:${letters(n)}:@bob:phone@alice',
  'notify:list a filter': (n) => 'notify:list:2026-01-02:${'a:' * n}',
  'notify:list dates over and over': (n) => 'notify:list${':2026-01-02' * n}',
  'notify:status an id': (n) => 'notify:status:${letters(n)}',
  'notify:fetch an id': (n) => 'notify:fetch:${letters(n)}',
  'notify:remove an id': (n) => 'notify:remove:${letters(n)}',
  'monitor a regex': (n) => 'monitor ${letters(n)}',
  'sync:from a regex': (n) => 'sync:from:5:limit:3:${'limit:' * n}x',
  'sync:from a regex of colons': (n) => 'sync:from:5:${':' * n}',
  'batch: blanks before the list': (n) => 'batch:${' ' * n}[]',
  'enroll: a namespace': (n) => 'enroll:listns:${letters(n)}',
  'enroll: an operation': (n) => 'enroll:${letters(n)}',
  'enroll: blanks before the JSON': (n) => 'enroll:list:${' ' * n}{}',
  'otp: a passcode': (n) => 'otp:put:${letters(n)}',
  'keys: a key name': (n) => 'keys:get:keyName:${letters(n)}',
  'config: a list of atSigns': (n) => 'config:block:add:@b${' @c' * n}',
  'config: a name': (n) => 'config:set:${letters(n)}=true',
  'stats a list of ids': (n) => 'stats:1${',22' * n}',
  'stats a regex': (n) => 'stats:3:${letters(n)}',
  'info text': (n) => 'info:${letters(n)}',
  'noop: digits': (n) => 'noop:${'1' * n}',
};

/// The commands that end with text handed on without being looked at.
final Map<String, String Function(int)> unreadShapes = {
  'an update: value': (n) => 'update:phone@alice ${letters(n)}',
  'an update:json: document': (n) => 'update:json:{${letters(n)}',
  'a notify: value': (n) => 'notify:@bob:phone@alice:${letters(n)}',
  'what follows messageType:text:': (n) =>
      'notify:messageType:text:${letters(n)}',
  'a batch: list': (n) => 'batch:[${letters(n)}',
  'the JSON of an enroll:': (n) => 'enroll:request:{${letters(n)}',
  'a clientConfig': (n) => 'from:@alice:clientConfig:{${letters(n)}',
};

/// How many times parsing [command] looks at a character.
int looksAt(String command) {
  final CommandVerb verb = CommandVerb.of(command)!;
  final reader = CommandReader(command, verb.fieldNames);
  try {
    verb.read(reader);
  } on SyntaxRefusal {
    // A refused command is measured as far as it was read.
  }
  expect(reader.examined, greaterThan(0), reason: 'asserts are not enabled');
  return reader.examined;
}

void main() {
  for (final MapEntry(key: shape, value: command) in shapes.entries) {
    test(
        'Given $shape, when the command is twice as long, '
        'then parsing it looks at no more than twice as many characters', () {
      final String once = command(100000);
      final String twice = command(200000);
      final int looks = looksAt(once);
      expect(looksAt(twice), lessThanOrEqualTo(2 * looks));
      expect(looks, lessThan(3 * once.length + 500));
    });
  }

  for (final MapEntry(key: shape, value: command) in unreadShapes.entries) {
    test(
        'Given $shape of 5,000,000 and of 10,000,000 characters, '
        'then parsing looks at the same few characters', () {
      final int looks = looksAt(command(5000000));
      expect(looks, lessThan(500));
      expect(looksAt(command(10000000)), looks);
    });
  }

  for (final MapEntry(key: shape, value: command) in {
    'an update: value': unreadShapes['an update: value']!,
    'an update: key': shapes['update: a key']!,
    'a notify: key of colons': shapes['notify: a key of colons with no owner']!,
    'a list of atSigns': shapes['config: a list of atSigns']!,
  }.entries) {
    test('Given $shape of 10,230,000 characters, then it is parsed in a second',
        () {
      final String text = command(shape.contains('list') ? 3410000 : 10230000);
      final watch = Stopwatch()..start();
      parseCommand(text);
      watch.stop();
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    });
  }
}
