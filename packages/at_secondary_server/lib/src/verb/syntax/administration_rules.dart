import 'package:at_secondary/src/verb/syntax/characters.dart';
import 'package:at_secondary/src/verb/syntax/command_reader.dart';
import 'package:at_secondary/src/verb/syntax/key_rules.dart';

const List<String> _enrollOperations = [
  'listns',
  'infons',
  'request',
  'approve',
  'deny',
  'revoke',
  'unrevoke',
  'list',
  'fetch',
  'delete',
  'update',
  'link',
];

/// `enroll`.
void readEnroll(CommandReader reader) {
  reader.expect('enroll:');
  final String operation =
      reader.takeOneOf('operation', _enrollOperations, exact: true);
  if (operation == 'listns' || operation == 'infons') {
    reader.expect(':');
    reader.takeRun('listNamespace', isListNamespaceChar, 'a namespace');
    return;
  }
  if (reader.takeWholeWord('force')) reader.fields['force'] = 'force';
  if (reader.atEnd) return;
  reader.take(':');
  reader.takeJson('enrollParams');
}

/// `otp`.
void readOtp(CommandReader reader) {
  reader.expect('otp:');
  final String operation = reader.takeOneOf(
      'operation', const ['get', 'put', 'list', 'delete'],
      exact: true);
  switch (operation) {
    case 'get':
      _readTtl(reader);
    case 'put':
      reader.expect(':');
      _readPasscode(reader);
      _readTtl(reader);
    case 'delete':
      reader.expect(':');
      if (reader.takeAnyOf('otp', const ['spp']) == null) {
        _readPasscode(reader);
      }
  }
}

/// `keys`.
void readKeys(CommandReader reader) {
  reader.expect('keys:');
  reader.takeOneOf('operation', const ['get'], exact: true);
  if (!reader.takeElement('keyName')) reader.refuse('":keyName:"');
  reader.takeRun('keyName', isVisible, 'a key name');
}

/// `config`.
void readConfig(CommandReader reader) {
  reader.expect('config:');
  if (reader.take('block:')) {
    _readBlock(reader);
    return;
  }
  final String operation = reader
      .takeOneOf('setOperation', const ['set', 'reset', 'print'], exact: true);
  reader.expect(':');
  final int start = reader.position;
  reader.skip(isAlpha, 'a config name');
  final String name = reader.since(start);
  reader.fields['configNew'] =
      operation == 'set' ? '$name${_readConfigValue(reader)}' : name;
}

/// `stats`.
void readStats(CommandReader reader) {
  reader.expect('stats');
  if (reader.atEnd) return;
  reader.expect(':');
  final int start = reader.position;
  _skipStatId(reader);
  final String first = reader.since(start);
  if ((first == '3' || first == '15') && reader.take(':')) {
    reader.fields['statId'] = first;
    reader.takeText('regex');
    return;
  }
  while (reader.take(',')) {
    _skipStatId(reader);
  }
  reader.fields['statId'] = reader.since(start);
}

/// `info`.
void readInfo(CommandReader reader) {
  reader.expect('info');
  if (reader.atEnd) return;
  if (!reader.take(':brief') && !reader.take(':mtlsbrief')) {
    reader.expect(':mtls');
  }
}

/// `noop`.
void readNoop(CommandReader reader) {
  reader.expect('noop:');
  reader.takeNumber('delayMillis');
}

/// `[ ":ttl:" ttl ]`.
void _readTtl(CommandReader reader) {
  if (reader.takeElement('ttl')) reader.takeNumber('ttl');
}

/// `passcode`.
void _readPasscode(CommandReader reader) => reader.takeRun(
    'otp', isWordChar, 'a passcode of at least 6 letters, digits and "_"',
    min: 6);

void _readBlock(CommandReader reader) {
  final String operation = reader
      .takeOneOf('operation', const ['show', 'add', 'remove'], exact: true);
  if (operation == 'show') return;
  reader.expect(':');
  final int start = reader.position;
  do {
    reader.expect('@');
    skipAtSignName(reader);
  } while (reader.take(' '));
  reader.fields['atSign'] = reader.since(start);
}

/// `"=" ( boolean / number )`, spelt as the grammar spells it.
String _readConfigValue(CommandReader reader) {
  reader.expect('=');
  if (reader.takeAnyOf('configNew', const ['true', 'false']) == null) {
    reader.takeNumber('configNew');
  }
  return '=${reader.fields['configNew']}';
}

/// `stat-id`.
void _skipStatId(CommandReader reader) {
  const String expected = 'a stat id of at most ${CommandReader.maxDigits}'
      ' digits, not beginning 0';
  if (reader.sees('0')) reader.refuse(expected);
  reader.skip(isDigit, expected, max: CommandReader.maxDigits);
}
