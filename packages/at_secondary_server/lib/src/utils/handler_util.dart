import 'dart:collection';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_commons/at_commons.dart';
import 'package:at_utils/at_utils.dart';

/// The most characters a command has before its value, or in all when it
/// carries none.
const int maxLengthBeforeValue = 262144;

/// Why a command longer than [maxLengthBeforeValue] allows is refused.
const String _tooLongBeforeValue =
    'a command has at most $maxLengthBeforeValue characters before its value';

/// The fields of [command], throwing [InvalidSyntaxException] when it is not
/// one the grammar allows.
HashMap<String, String?> getVerbParam(String command) {
  final ParsedCommand parsed = parseCommand(command);
  if (parsed is! CommandFields) {
    throw InvalidSyntaxException('Syntax Exception');
  }
  return parsed.fields;
}

/// Throws [InvalidSyntaxException] when [command], read as [fields], is longer
/// than [maxLengthBeforeValue] allows.
void checkLengthBeforeValue(String command, HashMap<String, String?> fields) {
  if (command.length - _valueLength(command, fields) > maxLengthBeforeValue) {
    throw InvalidSyntaxException(_tooLongBeforeValue);
  }
}

/// How much of [command], read as [fields], is its value: what an `update:` or
/// `notify:` carries, JSON other than a clientConfig, or a retired text.
int _valueLength(String command, HashMap<String, String?> fields) {
  if (fields[AtConstants.messageType] == 'text') {
    return command.length;
  }
  final String? value = fields[AtConstants.atValue] ??
      fields['json'] ??
      fields[AtConstants.enrollParams];
  return value?.length ?? 0;
}

int validateTTR(int ttrMs) {
  if (ttrMs <= -2) {
    throw InvalidSyntaxException(
        'Valid values for TTR are -1 and greater than or equal to 0');
  }
  return ttrMs;
}

/// Validates the TTR and CCD metadata.
Map<String, dynamic> validateCacheMetadata(
    AtMetaData? metadata, int? ttrMillis, bool? ccd) {
  // If metadata is null, key is new.
  // When key is new, If TTR is populated and CCD is not populated, CCD defaults to false.
  // If TTR is not populated and CCD is populated, Throw InvalidSyntaxException.
  if (metadata == null) {
    ccd = AtMetadataUtil.validateCascadeDelete(ttrMillis, ccd);
  }
  // If metadata is not null, key is existing.
  if (metadata != null) {
    // On existing key, when TTR and CCD are set, update TTR and CCD values.
    if (ttrMillis != null && ccd != null) {
      ccd = AtMetadataUtil.validateCascadeDelete(ttrMillis, ccd);
    }
    // On existing key, if TTR is null and CCD is populated, get existing TTR value.
    if (ttrMillis == null && ccd != null) {
      if (metadata.ttr != null) {
        ttrMillis = metadata.ttr;
        ccd = AtMetadataUtil.validateCascadeDelete(ttrMillis, ccd);
      }
    }
    // On existing key, if CCD is null and TTR is populated, get existing CCD value.
    if (ccd == null && ttrMillis != null) {
      ccd = metadata.isCascade;
      ccd ??= false;
      ttrMillis = validateTTR(ttrMillis);
    }
  }
  var valueMap = {AtConstants.ttr: ttrMillis, AtConstants.ccd: ccd};
  return valueMap;
}
