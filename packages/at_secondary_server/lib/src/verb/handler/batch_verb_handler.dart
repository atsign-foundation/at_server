import 'dart:collection';
import 'dart:convert';
import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/utils/logging_util.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/change_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/delete_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/local_lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/notify_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/proxy_lookup_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_meta_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/update_verb_handler.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_server_spec/at_verb_spec.dart';
import 'package:at_server_spec/at_server_spec.dart';

/// An entry of a batch: its id, its command, and the handler that runs it.
typedef _Entry = ({int? id, String command, AbstractVerbHandler handler});

/// A change a batch committed: the handler that made it and its answer.
typedef _Change = ({ChangeVerbHandler handler, Response response});

/// Handles `batch:`: checks every entry is a command a batch may carry, then
/// runs them in order, answering each in the batch's response. The last change
/// a batch commits is announced to monitors after that response is written.
///
/// With `abortOnFailure`, each entry after the first that fails is answered as
/// skipped and its command is not run. An entry fails when its answer carries
/// an error code.
class BatchVerbHandler extends AbstractVerbHandler {
  static Batch batch = Batch();
  final VerbHandlerManager verbHandlerManager;

  /// The last change each batch committed, keyed by that batch's own response.
  final Expando<_Change> _lastChanges = Expando();

  BatchVerbHandler(super.keyStore, this.verbHandlerManager);

  /// Why a batch is refused whole: the entry at [position], counting from 1,
  /// is not a command a batch may carry.
  static String refusal(int position) =>
      'a batch may carry only lookup, llookup, plookup, notify, update and'
      ' delete; entry $position is not one';

  @override
  CommandVerb get commandVerb => CommandVerb.batch;

  @override
  String get syntaxRefusalText => 'a batch is a list of entries';

  // Method to return Instance of verb belongs to this VerbHandler
  @override
  Verb getVerb() {
    return batch;
  }

  // Method which will process update Verb
  // This will process given verb and write response to response object
  // Input : Response, verbParams, AtConnection
  @override
  Future<void> processVerb(
      Response response,
      HashMap<String, String?> verbParams,
      InboundConnection atConnection) async {
    var batchCommand = verbParams['json']!;
    final bool abortOnFailure = verbParams['abortOnFailure'] != null;
    final List<Object?> batchJson;
    try {
      batchJson = jsonDecode(batchCommand);
    } on FormatException {
      throw InvalidSyntaxException(syntaxRefusalText);
    }
    final List<_Entry> entries = [];
    for (final (int index, Object? value) in batchJson.indexed) {
      final _Entry? entry = _carried(value);
      if (entry == null) {
        logger.warning('Refusing a batch of ${batchJson.length} entries on'
            ' session ${atConnection.metaData.sessionID}: entry ${index + 1}'
            ' is not a command a batch may carry');
        throw InvalidSyntaxException(refusal(index + 1));
      }
      entries.add(entry);
    }
    var batchResponses = <BatchResponse>[];
    _Change? lastChange;
    bool stopped = false;
    for (final _Entry entry in entries) {
      if (stopped) {
        batchResponses.add(BatchResponse.skipped(entry.id));
        continue;
      }
      final Response answer = await _answerTo(entry, atConnection);
      stopped = abortOnFailure && answer.errorCode != null;
      batchResponses.add(BatchResponse(entry.id, answer));
      // NOTE a write with no commit answers -1 and has nothing for a monitor
      // to sync.
      if (entry.handler case final ChangeVerbHandler handler
          when handler.isChange(answer) && answer.data != '-1') {
        lastChange = (handler: handler, response: answer);
      }
    }
    response.data = jsonEncode(batchResponses);
    _lastChanges[response] = lastChange;
  }

  /// The answer to [entry]: its handler's, or the error its command threw.
  Future<Response> _answerTo(
      _Entry entry, InboundConnection atConnection) async {
    try {
      return await entry.handler.processInternal(entry.command, atConnection);
    } on Exception catch (e) {
      logger.info('Entry ${entry.id} of a batch on session'
          ' ${atConnection.metaData.sessionID}: ${sanitiseForLogging('$e')}');
      return _failed(e);
    } on Error catch (e, st) {
      logger.severe('${sanitiseForLogging('$e')} running entry ${entry.id}'
          ' of a batch on session ${atConnection.metaData.sessionID}\n$st');
      return _failed(InternalServerError('$e'));
    }
  }

  /// Writes the batch's answer, then announces the last change it committed.
  @override
  Future<void> writeAnswer(InboundConnection atConnection, Response response,
      {required bool thenClose}) async {
    await super.writeAnswer(atConnection, response, thenClose: thenClose);
    final _Change? change = _lastChanges[response];
    if (change != null) {
      await change.handler.announce(change.response);
    }
  }

  /// The answer to an entry whose command threw [e]: its error code, or
  /// AT0011 for an exception that has none.
  Response _failed(Exception e) {
    final GlobalExceptionHandler errors = GlobalExceptionHandler.getInstance();
    final String code = errors.getErrorCode(e) ?? 'AT0011';
    return Response()
      ..errorCode = code
      ..errorMessage = errors.getErrorDescription(code);
  }

  /// [value] as an entry, when it is one whose command a batch may carry,
  /// else null.
  _Entry? _carried(Object? value) {
    if (value is! Map) {
      return null;
    }
    final Object? id = value['id'];
    final Object? command = value['command'];
    if ((id != null && id is! int) || command is! String) {
      return null;
    }
    final VerbHandler? handler = verbHandlerManager.getVerbHandler(command);
    final bool carried = handler is LookupVerbHandler ||
        handler is LocalLookupVerbHandler ||
        handler is ProxyLookupVerbHandler ||
        handler is NotifyVerbHandler &&
            !NotifyVerbHandler.isNotifyAll(command) ||
        handler is UpdateVerbHandler ||
        handler is UpdateMetaVerbHandler ||
        handler is DeleteVerbHandler;
    return carried
        ? (
            id: id as int?,
            command: command,
            handler: handler as AbstractVerbHandler
          )
        : null;
  }
}
