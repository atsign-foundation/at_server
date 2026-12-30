import 'dart:collection';
import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'abstract_verb_handler.dart';
import 'package:at_server_spec/at_verb_spec.dart';

class NoOpVerbHandler extends AbstractVerbHandler {
  static NoOp noOpVerb = NoOp();

  NoOpVerbHandler(super.keyStore);

  @override
  CommandVerb get commandVerb => CommandVerb.noop;

  @override
  Verb getVerb() => noOpVerb;

  @override
  Future<void> processVerb(
      Response response,
      HashMap<String, String?> verbParams,
      InboundConnection atConnection) async {
    // as per NoOp documentation, delayMillis may not be more than 5000
    var delayMillis = int.parse(verbParams['delayMillis']!);
    if (delayMillis > 5000) {
      throw IllegalArgumentException(
          "${noOpVerb.usage()} where the duration maximum is 5000 milliseconds");
    }
    await Future.delayed(Duration(milliseconds: delayMillis));
    response.data = 'ok';
  }
}
