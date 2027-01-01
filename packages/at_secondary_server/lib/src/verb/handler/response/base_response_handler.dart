import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/exception/global_exception_handler.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/utils/logging_util.dart';
import 'package:at_secondary/src/verb/handler/response/response_handler.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_utils/at_logger.dart';

abstract class BaseResponseHandler implements ResponseHandler {
  late AtSignLogger logger;
  BaseResponseHandler() {
    logger = AtSignLogger(runtimeType.toString());
  }

  @override
  Future<void> process(
      AtConnection connection, Response response, Verb verb) async {
    var result = response.data;
    try {
      var atConnectionMetadata =
          connection.metaData as InboundConnectionMetadata;
      var isAuthenticated = atConnectionMetadata.isAuthenticated;
      var atSign = AtSecondaryServerImpl.getInstance().currentAtSign;
      var isPolAuthenticated = connection.metaData.isPolAuthenticated;
      var fromAtSign = atConnectionMetadata.fromAtSign;
      var prompt = isAuthenticated
          ? '$atSign@'
          : (isPolAuthenticated ? '$fromAtSign@' : '@');
      String? responseMessage;
      if (response.isError) {
        final String errorText =
            GlobalExceptionHandler.asOneLine('${response.errorMessage}');
        logger.info(errorText);
        responseMessage = 'error:${response.errorCode}:$errorText\n$prompt';
      } else {
        responseMessage = getResponseMessage(result, prompt)!;
        if (!_isOneLine(responseMessage, prompt)) {
          // NOTE the text of the answer stays out of the log line.
          logger.warning('$atSign: the answer to ${verb.name()} on'
              ' ${describeInboundConnection(atConnectionMetadata)} is not one'
              ' line (${responseMessage.length - prompt.length - 1}'
              ' characters); answering AT0011');
          await GlobalExceptionHandler.getInstance().handle(
              LookupException('the answer to ${verb.name()} is not one line'),
              atConnection: connection);
          return;
        }
      }
      await connection.write(responseMessage);
    } on Exception catch (e, st) {
      logger.severe('exception in writing response to socket:${e.toString()}');
      await GlobalExceptionHandler.getInstance()
          .handle(e, stackTrace: st, atConnection: connection);
    }
  }

  /// Whether [message] holds no carriage return, and no line feed but the one
  /// before its [prompt].
  static bool _isOneLine(String message, String prompt) {
    final int lineFeed = message.indexOf('\n');
    return !message.contains('\r') &&
        (lineFeed == -1 || lineFeed == message.length - prompt.length - 1);
  }

  /// Construct a response message from verb result and the prompt to return to the user
  /// @params - result of the processed [Verb]
  /// @params - prompt to return to the user. e.g. @ or @alice@
  /// @return - response message to write to requesting connection
  String? getResponseMessage(String? verbResult, String prompt);
}
