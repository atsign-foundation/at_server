import 'package:at_secondary/src/verb/syntax/characters.dart';
import 'package:at_secondary/src/verb/syntax/command_reader.dart';

const String _anAtSign = 'an atSign';
const String _aKey = 'a key';

/// `atsign-name`, as [field].
void readAtSignName(CommandReader reader, String field) =>
    reader.takeRun(field, isPartChar, _anAtSign);

/// `atsign-name` after its `@`, which is not a field of its own.
void skipAtSignName(CommandReader reader) => reader.skip(isPartChar, _anAtSign);

/// `[ scope ]`, or `[ stored-scope ]`, whose `public` sets [publicField] to
/// [publicText]. Returns whether there was one.
bool readScope(CommandReader reader, String publicField, String publicText) {
  if (reader.takeFlag('public', exact: true)) {
    reader.fields[publicField] = publicText;
    return true;
  }
  if (reader.take(':@')) {
    readAtSignName(reader, 'forAtSign');
    return true;
  }
  return false;
}

/// `[ stored-scope ]`.
bool readStoredScope(CommandReader reader) =>
    readScope(reader, 'isPublic', 'true');

/// `[ cached ]`.
void readCached(CommandReader reader) {
  if (reader.takeFlag('cached', exact: true)) {
    reader.fields['isCached'] = 'true';
  }
}

/// `key`.
void readKey(CommandReader reader) =>
    reader.takeRun('atKey', isPartChar, _aKey);

/// `owner`.
void readOwner(CommandReader reader) {
  reader.expect('@');
  readAtSignName(reader, 'atSign');
}

/// `":" key owner`, the owner optional where [ownerOptional], or where
/// [scoped] is false `":"` [reservedKey], a key that begins `privatekey:` and
/// has neither scope nor owner.
void readKeyOrReserved(CommandReader reader, String reservedKey, bool scoped,
    {required bool ownerOptional}) {
  if (!scoped && reader.seesElement('privatekey')) {
    reader.expect(':');
    reader.takeOneOf('atKey', [reservedKey]);
    return;
  }
  reader.expect(':');
  readKey(reader);
  if (!ownerOptional || reader.sees('@')) readOwner(reader);
}

/// `read-key`.
void readReadKey(CommandReader reader) {
  final int start = reader.position;
  if (!reader.takeLeading('private')) reader.takeLeading('local');
  _readKeyFrom(reader, start);
}

/// `lookup-key`.
void readLookupKey(CommandReader reader) {
  final int start = reader.position;
  reader.takeLeading('cached', exact: true);
  if (reader.take('@')) {
    skipAtSignName(reader);
    reader.expect(':');
  } else if (!reader.takeLeading('public', exact: true) &&
      !reader.takeLeading('private')) {
    reader.takeLeading('local');
  }
  _readKeyFrom(reader, start);
}

/// `1*part-char`, handed on with the prefixes read since [start].
void _readKeyFrom(CommandReader reader, int start) {
  reader.skip(isPartChar, _aKey);
  reader.fields['atKey'] = reader.since(start);
}
