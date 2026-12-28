import 'package:at_secondary/src/verb/syntax/characters.dart';
import 'package:at_secondary/src/verb/syntax/command_reader.dart';
import 'package:at_secondary/src/verb/syntax/key_rules.dart';
import 'package:at_secondary/src/verb/syntax/metadata_rules.dart';
import 'package:at_secondary/src/verb/syntax/record_rules.dart';

const String _anId = 'an id of letters, digits, "_" and "-"';

/// `notify`.
void readNotify(CommandReader reader) {
  reader.expect('notify');
  if (reader.takeElement('id')) {
    reader.takeRun('id', isIdChar, '$_anId, at most 36 of them', max: 36);
  }
  for (final String operation in const ['update', 'delete']) {
    if (reader.takeFlag(operation)) {
      reader.fields['operation'] = operation;
      break;
    }
  }
  if (reader.takeElement('messageType') &&
      reader.takeOneOf('messageType', const ['key', 'text']) == 'text') {
    reader.expect(':');
    reader.skipRest();
    return;
  }
  _readNotifyRecord(reader);
}

/// `notify-record`, after its `message-type`.
void _readNotifyRecord(CommandReader reader) {
  readPriority(reader);
  if (reader.takeElement('strategy')) {
    reader.takeOneOf('strategy', const ['all', 'latest']);
  }
  if (reader.takeElement('latestN')) reader.takeNumber('latestN');
  if (reader.takeElement('notifier')) {
    reader.takeRun('notifier', isNotifierChar, 'a notifier');
  }
  if (reader.takeElement('ttln')) reader.takeNumber('ttln');
  if (reader.takeElement('eAtn')) {
    reader.takeTimestamp('notificationExpiresAt');
  }
  if (reader.takeFlag('eph')) reader.fields['ephemeral'] = 'eph';
  readMetadata(reader);
  if (!reader.take(':@')) reader.refuse('a recipient, ":@" and an atSign');
  readAtSignName(reader, 'forAtSign');
  reader.expect(':');
  _readNotifyKey(reader);
  if (reader.atEnd) return;
  readOwner(reader);
  if (reader.take(':')) reader.takeUnread('value');
}

void _readNotifyKey(CommandReader reader) {
  const String expected = 'a key that does not begin with ":"';
  if (reader.sees(':')) reader.refuse(expected);
  reader.takeRun('atKey', isNotifyKeyChar, expected);
}

/// `notify-list`.
void readNotifyList(CommandReader reader) {
  reader.expect('notify:list');
  for (final String field in const ['fromDate', 'toDate']) {
    if (!reader.sees(':') || !reader.seesYear(ahead: 1)) break;
    reader.expect(':');
    reader.takeDate(field);
  }
  if (reader.atEnd) return;
  reader.expect(':');
  if (reader.seesYear()) reader.refuse('at most two dates');
  reader.takeText('regex');
}

/// `notify-status`.
void readNotifyStatus(CommandReader reader) {
  reader.expect('notify:status:');
  reader.takeRun('notificationId', isIdChar, _anId);
}

/// `notify-fetch`.
void readNotifyFetch(CommandReader reader) {
  reader.expect('notify:fetch:');
  reader.takeRun('notificationId', isIdChar, _anId);
}

/// `notify-remove`.
void readNotifyRemove(CommandReader reader) {
  reader.expect('notify:remove:');
  reader.takeRun('id', isIdChar, _anId);
}

/// `monitor`.
void readMonitor(CommandReader reader) {
  reader.expect('monitor');
  for (final String word in const [
    'strict',
    'selfNotifications',
    'multiplexed'
  ]) {
    if (reader.takeWholeWord(word)) reader.fields[word] = word;
  }
  if (reader.take(':')) reader.takeNumber('epochMillis');
  if (reader.atEnd) return;
  reader.expect(' ');
  reader.takeText('regex');
}
