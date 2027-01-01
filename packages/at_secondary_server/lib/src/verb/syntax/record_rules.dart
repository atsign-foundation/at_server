import 'package:at_secondary/src/verb/syntax/characters.dart';
import 'package:at_secondary/src/verb/syntax/command_reader.dart';
import 'package:at_secondary/src/verb/syntax/key_rules.dart';
import 'package:at_secondary/src/verb/syntax/metadata_rules.dart';

/// `update`.
void readUpdate(CommandReader reader) {
  reader.expect('update');
  _readNc(reader);
  if (reader.takeElement('json')) {
    reader.takeJson('json');
    return;
  }
  final bool expects = reader.takeElement('expect');
  if (expects) _readExpected(reader);
  readMetadata(reader);
  if (expects) {
    _readScopedKey(reader);
  } else {
    final bool scoped = readScope(reader, 'publicScope', 'public');
    readKeyOrReserved(reader, 'privatekey:at_pkam_publickey', scoped,
        ownerOptional: false);
  }
  reader.expect(' ');
  reader.takeText('value');
}

/// `update-meta`.
void readUpdateMeta(CommandReader reader) {
  reader.expect('update:meta');
  _readNc(reader);
  _readScopedKey(reader);
  readMetadata(reader);
}

/// `delete`.
void readDelete(CommandReader reader) {
  reader.expect('delete');
  if (reader.takeElement('dAt')) reader.takeTimestamp('deletedAt');
  _readNc(reader);
  if (reader.takeFlag('force')) reader.fields['force'] = 'force';
  readPriority(reader);
  readCached(reader);
  final bool scoped = readStoredScope(reader);
  readKeyOrReserved(reader, 'privatekey:at_secret', scoped,
      ownerOptional: true);
}

/// `[ ":priority:" priority ]`.
void readPriority(CommandReader reader) {
  if (reader.takeElement('priority')) {
    reader.takeOneOf('priority', const ['low', 'medium', 'high']);
  }
}

/// `llookup`.
void readLlookup(CommandReader reader) {
  reader.expect('llookup');
  for (final String detail in _details) {
    if (reader.takeFlag(detail)) {
      reader.fields['operation'] = detail;
      break;
    }
  }
  readCached(reader);
  readStoredScope(reader);
  reader.expect(':');
  readReadKey(reader);
  readOwner(reader);
}

/// `lookup`.
void readLookup(CommandReader reader) {
  reader.expect('lookup:');
  _readBypassCacheAndDetail(reader);
  readLookupKey(reader);
  readOwner(reader);
}

/// `plookup`.
void readPlookup(CommandReader reader) {
  reader.expect('plookup:');
  _readBypassCacheAndDetail(reader);
  readKey(reader);
  readOwner(reader);
}

/// `scan`.
void readScan(CommandReader reader) {
  reader.expect('scan');
  if (reader.takeWord(':cl')) reader.fields['commitLog'] = '';
  if (reader.takeElement('showhidden')) reader.takeBoolean('showhidden');
  if (reader.sees(':@')) _readScanAtSign(reader);
  if (reader.takeElement('page')) reader.takeNumber('page');
  if (reader.atEnd) return;
  reader.expect(' ');
  reader.takeRun('regex', isVisible, 'text without a space as regex');
}

/// `sync-from`.
void readSyncFrom(CommandReader reader) {
  reader.expect('sync:from:');
  reader.takeNumberOrMinusOne('from_commit_seq');
  if (reader.takeElement('limit')) reader.takeNumber('limit');
  if (reader.takeElement('skipDeletesUntil')) {
    reader.takeNumber('skipDeletesUntil');
  }
  if (reader.atEnd) return;
  if (reader.seesElement('limit') || reader.seesElement('skipDeletesUntil')) {
    reader.refuse('limit, then skipDeletesUntil, each once');
  }
  reader.expect(':');
  reader.takeText('regex');
}

/// `batch`.
void readBatch(CommandReader reader) {
  reader.expect('batch:');
  reader.takeJson('json', opening: '[');
}

const List<String> _details = ['meta', 'all'];

/// The most digits a `version` has: Hive keeps a number as a double, which is
/// exact to 15 digits.
const int _maxVersionDigits = 15;

void _readNc(CommandReader reader) {
  if (reader.takeFlag('nc')) reader.fields['noCommit'] = '';
}

/// `expected`.
void _readExpected(CommandReader reader) {
  if (reader.takeAnyOf('expect', const ['none']) != null) return;
  // NOTE a version has no leading zero, so nothing but a ":" follows a 0.
  if (reader.take('0')) {
    reader.fields['expect'] = '0';
    return;
  }
  reader.takeRun('expect', isDigit,
      'none, or a version of at most $_maxVersionDigits digits, as expect',
      max: _maxVersionDigits);
}

/// `[ scope ] ":" key owner`.
void _readScopedKey(CommandReader reader) {
  readScope(reader, 'publicScope', 'public');
  reader.expect(':');
  readKey(reader);
  readOwner(reader);
}

void _readBypassCacheAndDetail(CommandReader reader) {
  if (reader.takeLeading('bypassCache')) {
    reader.takeBoolean('bypassCache');
    reader.expect(':');
  }
  for (final String detail in _details) {
    if (reader.takeLeading(detail)) {
      reader.fields['operation'] = detail;
      break;
    }
  }
}

/// `scan-atsign`, whose field keeps its `@`.
void _readScanAtSign(CommandReader reader) {
  reader.expect(':');
  final int start = reader.position;
  reader.expect('@');
  skipAtSignName(reader);
  reader.fields['forAtSign'] = reader.since(start);
}
