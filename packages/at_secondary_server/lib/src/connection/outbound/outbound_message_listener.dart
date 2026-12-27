import 'dart:async';
import 'dart:convert';
import 'dart:math' show min;
import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/outbound/outbound_client.dart';
import 'package:at_secondary/src/connection/outbound/outbound_connection.dart';
import 'package:at_secondary/src/utils/logging_util.dart';
import 'package:at_utils/at_logger.dart';
import 'package:clock/clock.dart';
import 'package:logging/logging.dart' show Level;
import 'package:meta/meta.dart';

/// Reads what another atServer sends to an [OutboundClient]: one line for each
/// request, as the answer to it. Anything else the peer sends is dropped.
class OutboundMessageListener {
  static final RegExp _errorPrefix = RegExp('^error:');
  static const int _newLine = 10;
  static const int _colon = 58;
  static const int _at = 64;

  OutboundClient outboundClient;
  var logger = AtSignLogger('OutboundMessageListener');

  /// The part of the answer that has arrived, while [_awaitingAnswer].
  final _buffer = ByteBuffer(capacity: 10240000);

  /// Whether a request has been sent whose answer has not arrived in full.
  bool _awaitingAnswer = false;

  /// The answer to the request in hand, until [read] takes it.
  String? _answer;

  /// This atServer's own prompt while it is the answer awaited, else null.
  String? _ownPrompt;

  /// Whether what has arrived is still compared with [_ownPrompt].
  bool _matchingPrompt = false;

  /// How long since the peer last sent bytes this listener KEPT.
  ///
  /// A stopwatch rather than wall-clock timestamps: [DateTime.now] can step
  /// backwards (an NTP correction), which would make an elapsed-time check
  /// negative and leave [read] spinning while it holds the client's
  /// request/response mutex.
  ///
  /// [read] bounds a response two ways: a total budget for the whole
  /// exchange, and this, the gap it will tolerate between one chunk and the
  /// next. A large response arriving steadily is not the same thing as a
  /// peer that has stopped answering, and a single total budget cannot tell
  /// them apart — it either cuts off a response that was still coming, or
  /// waits out the full budget on a peer that is never going to reply.
  final Stopwatch _sinceLastReceived = clock.stopwatch()..start();

  /// Completed to wake a waiting [read] when the answer arrives or the
  /// connection closes. Replaced for each wait, since a [Completer] completes
  /// once, and null while nobody waits.
  Completer<void>? _wake;

  /// The connection this listener was created for.
  ///
  /// Held rather than read back from [outboundClient] each time, because a
  /// client can replace both its connection and its listener
  /// ([OutboundClient] does exactly that when a peer closes the socket rather
  /// than answering a verb it does not understand). The listener left behind
  /// stays subscribed to the socket it was made for, and when that socket
  /// finally ends it must tear down THAT connection -- not whichever one has
  /// since taken its place.
  final OutboundSocketConnection? _connection;

  OutboundMessageListener(this.outboundClient)
      : _connection = outboundClient.outboundConnection {
    _connection?.closed.then((_) => _wakeReader());
  }

  void _wakeReader() {
    var wake = _wake;
    _wake = null;
    if (wake != null && !wake.isCompleted) {
      wake.complete();
    }
  }

  /// Listens to the underlying connection's socket if the connection is created.
  /// @throws [AtConnectException] if the connection is not yet created
  void listen() async {
    logger.finest(
        'Calling outbound underlying.listen within runZonedGuarded block');

    runZonedGuarded(() {
      _connection?.underlying.listen(messageHandler,
          onDone: _finishedHandler, onError: _errorHandler);
      _connection?.metaData.isListening = true;
    }, (Object error, StackTrace st) {
      logger.warning(
          'runZonedGuarded received error $error - calling _errorHandler to close connection');
      _errorHandler(error, st);
    });
  }

  /// Starts awaiting the answer to a request, discarding whatever an earlier
  /// one left. [OutboundClient] calls this immediately before it writes the
  /// request, under its request/response mutex.
  ///
  /// [ownPrompt] is given for `pol` alone, whose answer has no line end: it is
  /// this atServer's own prompt, `@<atSign>@`.
  void beginExchange({String? ownPrompt}) {
    _answer = null;
    _ownPrompt = ownPrompt;
    _matchingPrompt = ownPrompt != null;
    _buffer.clear();
    _awaitingAnswer = true;
    _sinceLastReceived.reset();
  }

  /// Removes whatever [line] holds up to the last `@` before its first colon:
  /// a prompt which the peer wrote after its previous answer, or the end of
  /// one, which arrived in front of this answer. `@alice@data:x` is the answer
  /// `data:x`.
  List<int> _stripPrompt(List<int> line) {
    // NOTE on bytes, since a read can end inside a character of the prompt.
    final int colon = line.indexOf(_colon);
    return colon < 0 ? line : line.sublist(line.lastIndexOf(_at, colon) + 1);
  }

  /// Takes the bytes the peer sends up to the first line end as the answer to
  /// the request in hand, and drops the rest. Closes the connection if that
  /// line is longer than [_buffer] holds or is not valid UTF-8.
  @visibleForTesting
  Future<void> messageHandler(data) async {
    if (!_awaitingAnswer ||
        _connection == null ||
        _connection!.metaData.isStale ||
        _connection!.metaData.isClosed) {
      return;
    }
    final int lineEnd = data.indexOf(_newLine);
    final List<int> line = lineEnd < 0 ? data : data.sublist(0, lineEnd);
    if (_buffer.isOverFlow(line)) {
      logger.warning('Closing the connection to ${outboundClient.toAtSign}:'
          ' its answer is longer than ${_buffer.capacity} bytes');
      _closeOutboundClient();
      return;
    }
    _buffer.append(line);
    _sinceLastReceived.reset();
    if (_matchingPrompt) {
      _matchOwnPrompt(_ownPrompt!);
    }
    if (lineEnd < 0 || !_awaitingAnswer) {
      return;
    }
    try {
      _take(utf8.decode(_stripPrompt(_buffer.getData())).trim());
    } on FormatException catch (e) {
      logger.warning('Closing the connection to ${outboundClient.toAtSign}:'
          ' its answer is not valid UTF-8 ($e)');
      _closeOutboundClient();
    }
  }

  /// Takes the answer to `pol` as soon as [ownPrompt] has arrived, or can no
  /// longer arrive because the peer sent something else. An `error:` answer is
  /// left to end at its line end.
  ///
  /// The prompt that ends the answer to `from:` can arrive in front of either.
  void _matchOwnPrompt(String ownPrompt) {
    // NOTE compared one character per byte, since a read can end inside a
    // character.
    final String prompt = latin1.decode(utf8.encode(ownPrompt));
    final String arrived = latin1.decode(_buffer.getData());
    if (arrived.startsWith(prompt) || arrived.startsWith('@$prompt')) {
      _take(ownPrompt);
    } else if (arrived.startsWith('error:') || arrived.startsWith('@error:')) {
      // NOTE stops the matching, which copies all that has arrived each time.
      _matchingPrompt = false;
    } else if (!['@$prompt', prompt, 'error:', '@error:']
        .any((answer) => answer.startsWith(arrived))) {
      _take(utf8.decode(_buffer.getData(), allowMalformed: true));
    }
  }

  /// [answer] as an exception message quotes it: its first 2,100 characters.
  String _quoted(String answer) =>
      answer.length <= 2100 ? answer : '${answer.substring(0, 2100)}...';

  /// Holds [answer] for [read], and stops awaiting one.
  void _take(String answer) {
    if (logger.logger.isLoggable(Level.INFO)) {
      logger.info(logger.getAtConnectionLogMessage(
          _connection!.metaData, 'RCVD: ${sanitiseForLogging(answer)}'));
    }
    _answer = answer;
    _stopAwaiting();
    _wakeReader();
  }

  void _stopAwaiting() {
    _awaitingAnswer = false;
    _buffer.clear();
  }

  /// Returns the answer to the request in hand, waiting for it if need be.
  /// Note: Exceptions thrown here, if not handled anywhere else, will be handled in [AtSecondaryServerImpl._executeVerbCallBack].
  /// Throws the [AtException] for its code upon an 'error:...' response from
  /// the remote secondary, or [AtConnectException] when it has no usable code.
  /// Throws [AtConnectException] upon any other answer, except this atServer's
  /// own prompt when [beginExchange] was given it.
  /// Throws [AtTimeoutException] if the whole exchange exceeds
  /// [maxWaitMilliSeconds], or if nothing arrives from the peer for
  /// [transientWaitTimeMillis]. Both are needed: the first alone cannot tell
  /// a large response still arriving from a peer that has stopped answering.
  Future<String> read(
      {int maxWaitMilliSeconds = 30000,
      int transientWaitTimeMillis = 10000}) async {
    final sinceStart = clock.stopwatch()..start();
    _sinceLastReceived.reset();

    while (true) {
      // Before the connection's state: a peer that answers and then hangs up
      // has still answered.
      if (_answer != null) {
        String result = _answer!;
        _answer = null;
        if (_ownPrompt == null
            ? result.startsWith('data:')
            : result == _ownPrompt) {
          return result;
        } else if (result.startsWith('error:')) {
          // We can leave the connection open since an 'error:' response indicates normal functioning on the other end
          result = result.replaceFirst(_errorPrefix, '');
          _throwAtExceptionFromErrorResponse(result);
        } else {
          // any other response is unexpected and bad, so close the connection and throw an exception
          _closeOutboundClient();
          throw AtConnectException(
              "Unexpected response '${_quoted(result)}' from remote secondary ${outboundClient.toAtSign} at ${outboundClient.toHost}:${outboundClient.toPort}");
        }
      }
      // Once the connection is closed no response can ever arrive —
      // messageHandler drops data received on a closed connection — so
      // don't wait out the timeout. This matters when a peer closes the
      // connection instead of replying with an error upon receiving a verb
      // it does not understand (atServers up to v3.0.28 do this).
      if (_connection == null ||
          _connection!.metaData.isClosed ||
          _connection!.metaData.isStale) {
        _closeOutboundClient();
        throw AtConnectException(
            'Connection to remote secondary ${outboundClient.toAtSign}'
            ' at ${outboundClient.toHost}:${outboundClient.toPort}'
            ' was closed before a response was received');
      }
      // The whole exchange has run out of time.
      if (sinceStart.elapsedMilliseconds > maxWaitMilliSeconds) {
        _closeOutboundClient();
        throw AtTimeoutException(
            "No response after $maxWaitMilliSeconds millis from remote secondary ${outboundClient.toAtSign} at ${outboundClient.toHost}:${outboundClient.toPort}");
      }
      // Nothing has arrived for a while. A response that is still coming
      // keeps resetting this, so reaching it means the peer has gone quiet
      // rather than that the response is merely large.
      if (_sinceLastReceived.elapsedMilliseconds > transientWaitTimeMillis) {
        _closeOutboundClient();
        throw AtTimeoutException(
            "Nothing received for $transientWaitTimeMillis millis from remote"
            " secondary ${outboundClient.toAtSign} at ${outboundClient.toHost}:${outboundClient.toPort}");
      }
      // NOTE both budget checks are strict, so the wait runs 1 ms past the
      // nearer deadline; waking exactly on it would wait again for nothing.
      var untilDeadline = min(
              maxWaitMilliSeconds - sinceStart.elapsedMilliseconds,
              transientWaitTimeMillis - _sinceLastReceived.elapsedMilliseconds) +
          1;
      var wake = _wake ??= Completer<void>();
      await wake.future
          .timeout(Duration(milliseconds: untilDeadline), onTimeout: () {});
    }
  }

  AtException _throwAtExceptionFromErrorResponse(String errorResponse) {
    try {
      var errorMap = jsonDecode(errorResponse);
      if (errorMap
          case {
            'errorCode': String errorCode,
            'errorDescription': String errorDescription
          }) {
        throw AtExceptionUtils.get(errorCode, errorDescription);
      }
      throw AtConnectException(
          "Request to remote secondary ${outboundClient.toAtSign} at ${outboundClient.toHost}:${outboundClient.toPort} received error response '${_quoted(errorResponse)}'");
    } on FormatException {
      // Catching the FormatException to preserve backward compatibility - responses without jsonEncoding.
      // get error code and description from error response
      String? errorCode;
      try {
        errorCode = errorResponse.substring(
            errorResponse.indexOf('AT'), errorResponse.indexOf('-'));
        logger.finer('errorCode: $errorCode');
      } on Exception {
        logger.warning(
            'Unable to extract error code from errorResponse: ${sanitiseForLogging(errorResponse)}');
        // if we are unable to get errorCode from error response, do nothing
      } on Error {
        logger.warning(
            'Unable to extract error code from errorResponse: ${sanitiseForLogging(errorResponse)}');
        // if we are unable to get errorCode from error response, do nothing
      }
      if (errorCode != null && errorCode.isNotEmpty) {
        var errorDescription = errorResponse
            .substring(errorResponse.indexOf(errorCode) + errorCode.length + 1);
        throw AtExceptionUtils.get(errorCode, errorDescription);
      } else {
        throw AtConnectException(
            "Request to remote secondary ${outboundClient.toAtSign} at ${outboundClient.toHost}:${outboundClient.toPort} received error response '${_quoted(errorResponse)}'");
      }
    }
  }

  /// Logs the error and closes the [OutboundClient]
  void _errorHandler(error, StackTrace st) async {
    logger.severe(error.toString());
    _closeOutboundClient();
  }

  /// Closes the [OutboundClient]
  void _finishedHandler() async {
    logger.info('_finishedHandler called - closing connection');
    _closeOutboundClient();
  }

  _closeOutboundClient() {
    _stopAwaiting();
    // A listener outlives its connection when the client reconnects, and it
    // stays subscribed to the socket it was made for. When that socket
    // finally ends, closing through the client would tear down whichever
    // connection the client holds NOW -- a live one this listener has nothing
    // to do with. Close only our own and leave the rest alone.
    if (!identical(_connection, outboundClient.outboundConnection)) {
      logger.info('The socket for a replaced connection to'
          ' ${outboundClient.toAtSign} ended; closing that connection and'
          ' leaving the current one alone');
      _connection?.close();
      return;
    }
    // Changed the code here to no longer check if the client is invalid or not, since the outbound client can be
    // invalid if the *inbound* connection has become invalid, which can happen if the inbound client has closed
    // its socket immediately after making a request; this would in turn lead to the outbound client here not being
    // closed, which can't be right.
    // if (!outboundClient.isInValid()) {
    //   outboundClient.close();
    // }
    //
    // So, instead, we're just going to call close() on the outboundClient
    outboundClient.close();
  }
}
