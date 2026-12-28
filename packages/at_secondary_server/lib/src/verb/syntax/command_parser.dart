import 'dart:collection';

import 'package:at_secondary/src/verb/syntax/administration_rules.dart';
import 'package:at_secondary/src/verb/syntax/command_reader.dart';
import 'package:at_secondary/src/verb/syntax/login_rules.dart';
import 'package:at_secondary/src/verb/syntax/metadata_rules.dart';
import 'package:at_secondary/src/verb/syntax/notification_rules.dart';
import 'package:at_secondary/src/verb/syntax/record_rules.dart';

/// A verb of `docs/command-grammar.abnf`, named as its rule is.
///
/// Where the text one verb begins with also begins another's, the longer is
/// listed first.
enum CommandVerb {
  from('from:', readFrom, ['atSign', 'clientConfig']),
  to('to:', readTo, ['atSign']),
  cram('cram:', readCram, ['digest']),
  pkam('pkam:', readPkam,
      ['signingAlgo', 'hashingAlgo', 'enrollmentId', 'signature']),
  pol('pol', readPol, []),
  updateMeta('update:meta:', readUpdateMeta,
      ['noCommit', 'publicScope', 'forAtSign', 'atKey', 'atSign'],
      hasMetadata: true),
  update(
      'update:',
      readUpdate,
      [
        'noCommit',
        'json',
        'publicScope',
        'forAtSign',
        'atKey',
        'atSign',
        'value',
      ],
      hasMetadata: true),
  delete('delete:', readDelete, [
    'deletedAt',
    'noCommit',
    'force',
    'priority',
    'forAtSign',
    'atKey',
    'atSign',
  ]),
  lookup('lookup:', readLookup, _lookupFields),
  plookup('plookup:', readPlookup, _lookupFields),
  llookup(
      'llookup:', readLlookup, ['operation', 'forAtSign', 'atKey', 'atSign']),
  scan('scan', readScan,
      ['commitLog', 'showhidden', 'forAtSign', 'page', 'regex']),
  notifyList('notify:list', readNotifyList, ['fromDate', 'toDate', 'regex']),
  notifyStatus('notify:status', readNotifyStatus, ['notificationId']),
  notifyFetch('notify:fetch', readNotifyFetch, ['notificationId']),
  notifyRemove('notify:remove:', readNotifyRemove, ['id']),
  notify(
      'notify:',
      readNotify,
      [
        'id',
        'operation',
        'messageType',
        'priority',
        'strategy',
        'latestN',
        'notifier',
        'ttln',
        'notificationExpiresAt',
        'ephemeral',
        'forAtSign',
        'atKey',
        'atSign',
        'value',
      ],
      hasMetadata: true),
  monitor('monitor', readMonitor, [
    'strict',
    'selfNotifications',
    'multiplexed',
    'epochMillis',
    'regex',
  ]),
  syncFrom('sync:from', readSyncFrom,
      ['from_commit_seq', 'limit', 'skipDeletesUntil', 'regex']),
  batch('batch:', readBatch, ['json']),
  enroll('enroll:', readEnroll,
      ['operation', 'force', 'listNamespace', 'enrollParams']),
  otp('otp:', readOtp, ['operation', 'otp', 'ttl']),
  keys('keys:', readKeys, ['operation', 'keyName']),
  config('config:', readConfig,
      ['operation', 'atSign', 'setOperation', 'configNew']),
  stats('stats', readStats, ['statId', 'regex']),
  info('info', readInfo, []),
  noop('noop:', readNoop, ['delayMillis']);

  static const List<String> _lookupFields = [
    'bypassCache',
    'operation',
    'atKey',
    'atSign',
  ];

  final String _beginning;
  final List<String> _ownFields;

  /// Whether the verb's commands can carry `metadata`.
  final bool hasMetadata;

  /// Reads a command of this verb by its rule.
  final void Function(CommandReader reader) read;

  const CommandVerb(this._beginning, this.read, this._ownFields,
      {this.hasMetadata = false});

  /// The verb whose command [command] is, well formed or not, or null.
  static CommandVerb? of(String command) {
    for (final CommandVerb verb in values) {
      if (verb._begins(command)) return verb;
    }
    return null;
  }

  /// The fields that are null where a command does not send them.
  ///
  /// `isPublic` and `isCached`, of `delete` and `llookup`, are not among them:
  /// they are present only where they are sent.
  Iterable<String> get fieldNames =>
      hasMetadata ? _ownFields.followedBy(metadataFields) : _ownFields;

  bool _begins(String command) => switch (this) {
        pol => command == _beginning,
        info => command == _beginning || command.startsWith('$_beginning:'),
        _ => command.startsWith(_beginning),
      };
}

/// What [parseCommand] makes of a command.
sealed class ParsedCommand {
  /// The verb whose command it is, or null where no verb takes it.
  CommandVerb? get verb;
}

/// A command the grammar allows.
final class CommandFields implements ParsedCommand {
  @override
  final CommandVerb verb;

  /// The text of each field, null where the command does not send it.
  final HashMap<String, String?> fields;

  const CommandFields(this.verb, this.fields);
}

/// A command the grammar does not allow.
final class CommandRefusal implements ParsedCommand {
  @override
  final CommandVerb? verb;

  /// What the grammar allows where the command departs from it, without any of
  /// the command's text.
  final String reason;

  const CommandRefusal(this.verb, this.reason);
}

/// Reads [command] by the grammar in `docs/command-grammar.abnf`.
///
/// The value of an `update:` or `notify:`, and JSON after the bracket that
/// begins it, are handed on unread: the caller refuses a line terminator in
/// one, and the JSON decoder judges the JSON.
ParsedCommand parseCommand(String command) {
  final CommandVerb? verb = CommandVerb.of(command);
  if (verb == null) return const CommandRefusal(null, 'expected a verb');
  final reader = CommandReader(command, verb.fieldNames);
  try {
    verb.read(reader);
    reader.expectEnd();
  } on SyntaxRefusal catch (refusal) {
    return CommandRefusal(verb, refusal.reason);
  }
  return CommandFields(verb, reader.fields);
}
