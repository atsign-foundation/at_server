import 'package:at_secondary/src/verb/syntax/characters.dart';
import 'package:at_secondary/src/verb/syntax/command_reader.dart';

typedef _Element = (String, String, void Function(CommandReader, String));

/// The name, field and value of each element of `metadata`, in their order.
const List<_Element> _elements = [
  ('ttl', 'ttl', _number),
  ('ttb', 'ttb', _number),
  ('ttr', 'ttr', _numberOrMinusOne),
  ('ccd', 'ccd', _boolean),
  ('cAt', 'createdAt', _timestamp),
  ('uAt', 'updatedAt', _timestamp),
  ('eAt', 'expiresAt', _timestamp),
  ('aAt', 'availableAt', _timestamp),
  ('dataSignature', 'dataSignature', _tagText),
  ('sharedKeyStatus', 'sharedKeyStatus', _tagText),
  ('isBinary', 'isBinary', _boolean),
  ('isEncrypted', 'isEncrypted', _boolean),
  ('sharedKeyEnc', 'sharedKeyEnc', _tagText),
  ('pubKeyCS', 'pubKeyCS', _tagText),
  ('pubKeyHash', 'pubKeyHash', _tagText),
  ('hashingAlgo', 'hashingAlgo', _tagText),
  ('encoding', 'encoding', _tagText),
  ('encKeyName', 'encKeyName', _tagText),
  ('encAlgo', 'encAlgo', _tagText),
  ('ivNonce', 'ivNonce', _tagText),
  ('skeEncKeyName', 'skeEncKeyName', _tagText),
  ('skeEncAlgo', 'skeEncAlgo', _tagText),
  ('immutable', 'immutable', _boolean),
  ('appMetadata', 'appMetadata', _tagText),
];

/// The fields of `metadata`.
final List<String> metadataFields = List.unmodifiable([
  for (final (_, String field, _) in _elements) field,
]);

/// `metadata`.
void readMetadata(CommandReader reader) {
  for (final (String name, String field, takeValue) in _elements) {
    if (reader.takeElement(name)) takeValue(reader, field);
  }
}

void _number(CommandReader reader, String field) => reader.takeNumber(field);

void _numberOrMinusOne(CommandReader reader, String field) =>
    reader.takeNumberOrMinusOne(field);

void _boolean(CommandReader reader, String field) => reader.takeBoolean(field);

void _timestamp(CommandReader reader, String field) =>
    reader.takeTimestamp(field);

void _tagText(CommandReader reader, String field) =>
    reader.takeRun(field, isPartChar, 'text without a space, ":" or "@"');
