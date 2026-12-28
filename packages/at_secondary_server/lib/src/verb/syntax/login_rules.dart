import 'package:at_secondary/src/verb/syntax/characters.dart';
import 'package:at_secondary/src/verb/syntax/command_reader.dart';
import 'package:at_secondary/src/verb/syntax/key_rules.dart';

/// `from`.
void readFrom(CommandReader reader) {
  reader.expect('from:');
  _readSender(reader);
  if (reader.takeElement('clientConfig')) reader.takeJson('clientConfig');
}

/// `to`.
void readTo(CommandReader reader) {
  reader.expect('to:');
  _readSender(reader);
}

/// `cram`.
void readCram(CommandReader reader) {
  reader.expect('cram:');
  reader.takeText('digest');
}

/// `pkam`.
void readPkam(CommandReader reader) {
  reader.expect('pkam:');
  if (reader.takeLeading('signingAlgo')) {
    reader.takeOneOf(
        'signingAlgo', const ['ecc_secp256r1', 'rsa2048', 'mldsa65']);
    reader.expect(':');
  }
  if (reader.takeLeading('hashingAlgo')) {
    reader.takeOneOf('hashingAlgo', const ['sha256', 'sha512']);
    reader.expect(':');
  }
  if (reader.takeLeading('enrollmentId')) {
    reader.takeRun('enrollmentId', isPartChar, 'an enrollment id');
    reader.expect(':');
  }
  reader.takeRun('signature', isPartChar, 'a signature');
}

/// `pol`.
void readPol(CommandReader reader) => reader.expect('pol');

/// `sender`, whose field keeps its `@` when it is sent with one.
void _readSender(CommandReader reader) {
  final int start = reader.position;
  reader.take('@');
  skipAtSignName(reader);
  reader.fields['atSign'] = reader.since(start);
}
