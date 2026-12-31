import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/exception/http_request_without_alpn_exception.dart';
import 'package:at_secondary/src/server/at_secondary_config.dart';
import 'package:at_secondary/src/server/server_context.dart';
import 'package:at_secondary/src/utils/logging_util.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_utils/at_logger.dart' show AtSignLogger;

import 'inbound_connection_pool.dart';

// ignore: implementation_imports, unnecessary_import
import 'package:at_server_spec/src/at_rate_limiter/at_rate_limiter.dart';

/// Whether the connection [metaData] belongs to has logged in, as the Atsign's
/// own client or by pol as another atServer.
bool hasLoggedIn(AtConnectionMetaData metaData) =>
    metaData.isAuthenticated || metaData.isPolAuthenticated;

class InboundRateLimiter implements AtRateLimiter {
  /// The maximum number of requests allowed within the specified time frame.
  @override
  late int maxRequestsPerTimeFrame;

  /// The duration of the time frame within which requests are limited.
  @override
  late int timeFrameInMillis;

  /// A list of timestamps representing the times when requests were made.
  late final Queue<int> requestTimestampQueue;

  InboundRateLimiter() {
    maxRequestsPerTimeFrame = AtSecondaryConfig.maxEnrollRequestsAllowed;
    timeFrameInMillis = AtSecondaryConfig.timeFrameInMillis;
    requestTimestampQueue = Queue();
  }

  @override
  bool isRequestAllowed() {
    int currentTimeInMills = DateTime.now().millisecondsSinceEpoch;
    _checkAndUpdateQueue(currentTimeInMills);
    if (requestTimestampQueue.length < maxRequestsPerTimeFrame) {
      requestTimestampQueue.addLast(currentTimeInMills);
      return true;
    }
    return false;
  }

  /// Checks and updates the request timestamp queue based on the current time.
  ///
  /// This method removes timestamps from the queue that are older than the specified
  /// time window.
  ///
  /// [currentTimeInMillis] is the current time in milliseconds since epoch.
  void _checkAndUpdateQueue(int currentTimeInMillis) {
    if (requestTimestampQueue.isEmpty) return;
    int calculatedTime = (currentTimeInMillis - requestTimestampQueue.first);
    while (calculatedTime >= timeFrameInMillis) {
      requestTimestampQueue.removeFirst();
      if (requestTimestampQueue.isEmpty) break;
      calculatedTime = (currentTimeInMillis - requestTimestampQueue.first);
    }
  }
}

class InboundIdleChecker {
  AtSecondaryContext secondaryContext;
  InboundConnection connection;
  InboundConnectionPool? owningPool;

  InboundIdleChecker(this.secondaryContext, this.connection, this.owningPool) {
    lowWaterMarkRatio = secondaryContext.inboundConnectionLowWaterMarkRatio;
    progressivelyReduceAllowableInboundIdleTime =
        secondaryContext.progressivelyReduceAllowableInboundIdleTime;

    // As number of connections increases then the "allowable" idle time
    // reduces from the 'max' towards the 'min' value.
    unauthenticatedMaxAllowableIdleTimeMillis =
        secondaryContext.unauthenticatedInboundIdleTimeMillis;
    unauthenticatedMinAllowableIdleTimeMillis =
        secondaryContext.unauthenticatedMinAllowableIdleTimeMillis;

    authenticatedMaxAllowableIdleTimeMillis =
        secondaryContext.authenticatedInboundIdleTimeMillis;
    authenticatedMinAllowableIdleTimeMillis =
        secondaryContext.authenticatedMinAllowableIdleTimeMillis;
  }

  /// As number of connections increases then the "allowable" idle time
  /// reduces from the 'max' towards the 'min' value.
  late int unauthenticatedMaxAllowableIdleTimeMillis;

  /// As number of connections increases then the "allowable" idle time
  /// reduces from the 'max' towards the 'min' value.
  late int unauthenticatedMinAllowableIdleTimeMillis;

  /// As number of connections increases then the "allowable" idle time
  /// reduces from the 'max' towards the 'min' value.
  late int authenticatedMaxAllowableIdleTimeMillis;

  /// As number of connections increases then the "allowable" idle time
  /// reduces from the 'max' towards the 'min' value.
  late int authenticatedMinAllowableIdleTimeMillis;

  late double lowWaterMarkRatio;
  late bool progressivelyReduceAllowableInboundIdleTime;

  int calcAllowableIdleTime(double idleTimeReductionFactor,
          int minAllowableIdleTimeMillis, int maxAllowableIdleTimeMillis) =>
      (((maxAllowableIdleTimeMillis - minAllowableIdleTimeMillis) *
                  idleTimeReductionFactor) +
              minAllowableIdleTimeMillis)
          .floor();

  /// Get the idle time of the inbound connection since last write operation
  int _getIdleTimeMillis() {
    var lastAccessedTime = connection.metaData.lastAccessed;
    // if lastAccessedTime is not set, use created time
    lastAccessedTime ??= connection.metaData.created;
    var currentTime = DateTime.timestamp();
    return currentTime.difference(lastAccessedTime!).inMilliseconds;
  }

  /// Returns true if the client's idle time is greater than configured idle time.
  /// false otherwise
  bool _idleForLongerThanMax() {
    var idleTimeMillis = _getIdleTimeMillis();
    if (hasLoggedIn(connection.metaData)) {
      return idleTimeMillis > authenticatedMaxAllowableIdleTimeMillis;
    } else {
      return idleTimeMillis > unauthenticatedMaxAllowableIdleTimeMillis;
    }
  }

  bool isInValid() {
    // If we don't know our owning pool, OR we've disabled the new logic, just use old logic
    if (owningPool == null ||
        progressivelyReduceAllowableInboundIdleTime == false) {
      var retVal = _idleForLongerThanMax();
      return retVal;
    }

    // We do know our owning pool, so we'll use fancier logic.
    // Unauthenticated connections should be reaped increasingly aggressively as we approach max connections
    // Authenticated connections should also be reaped as we approach max connections, but a lot less aggressively
    // Ultimately, the caller (e.g. [InboundConnectionManager] decides **whether** to reap or not.
    int poolMaxConnections = owningPool!.getCapacity();
    int lowWaterMark = (poolMaxConnections * lowWaterMarkRatio).floor();
    int numConnectionsOverLwm =
        max(owningPool!.getCurrentSize() - lowWaterMark, 0);

    // We're past the low water mark. Let's use some fancier logic to mark connections invalid increasingly aggressively.
    double idleTimeReductionFactor =
        1 - (numConnectionsOverLwm / (poolMaxConnections - lowWaterMark));
    if (!hasLoggedIn(connection.metaData)) {
      // For **unauthenticated** connections, we deem invalid if idle time is greater than
      // ((maxIdleTime - minIdleTime) * (1 - numConnectionsOverLwm / (maxConnections - connectionsLowWaterMark))) + minIdleTime
      //
      // i.e. as the current number of connections grows past low-water-mark, the tolerated idle time reduces
      // Given: Max connections of 50, lwm of 25, max idle time of 605 seconds, min idle time of 5 seconds
      // When: current == 25, idle time allowable = (605-5) * (1 - 0/25) + 5 i.e. 600 * 1.0 + 5 i.e. 605
      // When: current == 40, idle time allowable = (605-5) * (1 - 15/25) + 5 i.e. 600 * 0.4 + 5 i.e. 245
      // When: current == 49, idle time allowable = (605-5) * (1 - 24/25) + 5 i.e. 600 * 0.04 + 5 i.e. 24 + 5 i.e. 29
      // When: current == 50, idle time allowable = (605-5) * (1 - 25/25) + 5 i.e. 600 * 0.0 + 5 i.e. 0 + 5 i.e. 5
      //
      // Given: Max connections of 50, lwm of 10, max idle time of 605 seconds, min idle time of 5 seconds
      // When: current == 10, idle time allowable = (605-5) * (1 - (10-10)/(50-10)) + 5 i.e. 600 * (1 - 0/40) + 5 i.e. 605
      // When: current == 20, idle time allowable = (605-5) * (1 - (20-10)/(50-10)) + 5 i.e. 600 * (1 - 10/40) + 5 i.e. 455
      // When: current == 30, idle time allowable = (605-5) * (1 - (30-10)/(50-10)) + 5 i.e. 600 * (1 - 20/40) + 5 i.e. 305
      // When: current == 40, idle time allowable = (605-5) * (1 - (40-10)/(50-10)) + 5 i.e. 600 * (1 - 30/40) + 5 i.e. 155
      // When: current == 49, idle time allowable = (605-5) * (1 - (49-10)/(50-10)) + 5 i.e. 600 * (1 - 39/40) + 5 i.e. 600 * .025 + 5 i.e. 20
      // When: current == 50, idle time allowable = (605-5) * (1 - (50-10)/(50-10)) + 5 i.e. 600 * (1 - 40/40) + 5 i.e. 600 * 0 + 5 i.e. 5
      int allowableIdleTime = calcAllowableIdleTime(
          idleTimeReductionFactor,
          unauthenticatedMinAllowableIdleTimeMillis,
          unauthenticatedMaxAllowableIdleTimeMillis);
      var actualIdleTime = _getIdleTimeMillis();
      var retVal = actualIdleTime > allowableIdleTime;
      return retVal;
    } else {
      // For authenticated connections
      // TODO (1) if the connection has a request in progress, we should never mark it as invalid
      // (2) otherwise, we will mark as invalid using same algorithm as above, but using authenticatedMinAllowableIdleTimeMillis
      int allowableIdleTime = calcAllowableIdleTime(
          idleTimeReductionFactor,
          authenticatedMinAllowableIdleTimeMillis,
          authenticatedMaxAllowableIdleTimeMillis);
      var actualIdleTime = _getIdleTimeMillis();
      var retVal = actualIdleTime > allowableIdleTime;
      return retVal;
    }
  }
}

class InboundCommandValidator {
  static final AtSignLogger logger = AtSignLogger('InboundCommandValidator');

  /// We only need enough of the buffer to identify the verb name (capped at 64
  /// chars below) and the optional subcommand, so for very long commands (e.g.
  /// large `update` values) we cap the decode here to a small prefix instead
  /// of decoding the entire payload twice (validator + listener).
  static const int _maxBytesForValidation = 256;

  /// Lower bound below which the buffer is too short to make a reliable
  /// verb / subcommand decision: validation must be deferred until either
  /// a terminating `\n` arrives or at least this many bytes have been
  /// accumulated.
  ///
  /// Computed as `max(verb.length + 1 + max_subcommand_length + 1)` across
  /// every [AtVerb] with `hasSubcommands == true`, where the candidate
  /// subcommands are the [Subcommand] enum values that the validator can
  /// match — the longest is `unrevoke` (8). The bound is
  /// `enroll:unrevoke` (6 + 1 + 8 + 1 = 16). Verbs without subcommands and
  /// the longest verb name (`llookup`/`plookup`/`monitor`, 7 chars) fit
  /// inside this bound.
  ///
  /// Below this bound, validating against a partial prefix would
  ///  (a) reject the legitimate first half of a fragmented command (e.g.
  ///      `'loo'` followed in a later TCP flow by `'kup:publickey@alice\n'`)
  ///      — `AtVerb.tryParse('loo')` returns null and we'd send a
  ///      spurious `error:` frame plus clear the buffer; and
  ///  (b) make the auth-required decision against a truncated subcommand
  ///      (e.g. `'enroll:revo'` would auth-pass before the `unrevoke`
  ///      subcommand's `requiresAuth: true` was observed).
  static const int minBytesForValidation = 16;

  /// The most bytes a connection that has not authenticated may have buffered
  /// and not yet taken.
  static const int maxUnauthenticatedCommandBytes = 65536;

  /// The most bytes an authenticated connection may have buffered and not yet
  /// taken.
  static const int maxAuthenticatedCommandBytes = 10240000;

  /// The most bytes [connection] may have buffered and not yet taken, counting
  /// every command waiting there, line ends included.
  static int maxCommandBytes(AtConnection connection) =>
      hasLoggedIn(connection.metaData)
          ? maxAuthenticatedCommandBytes
          : maxUnauthenticatedCommandBytes;

  static final RegExp _leadingLetters = RegExp('^[a-z]+');

  static final Utf8Decoder _allowMalformedUtf8 =
      Utf8Decoder(allowMalformed: true);

  /// The start of an HTTP/1.x request line, or the HTTP/2 connection
  /// preface. No atProtocol command starts this way: verbs are lower case.
  static final RegExp _httpRequestStart = RegExp(
      r'^(?:(?:GET|HEAD|POST|PUT|DELETE|OPTIONS|PATCH|TRACE|CONNECT) |PRI \* HTTP/2\.0)');

  /// Throws [HttpRequestWithoutAlpnException] when [command], which is not an
  /// atProtocol command, starts the way an HTTP request does.
  static void _refuseHttpRequest(String command) {
    if (_httpRequestStart.hasMatch(command)) {
      throw HttpRequestWithoutAlpnException();
    }
  }

  /// Validates the command in [bytes] for [connection], throwing
  /// [ConnectionInvalidException] when the connection is invalid,
  /// [HttpRequestWithoutAlpnException] when the command is not a verb but
  /// starts like an HTTP request, [InvalidSyntaxException] for any other
  /// unknown verb or one longer than 64 characters, and
  /// [UnAuthenticatedException] when the verb needs an authenticated
  /// connection that [connection] is not. The command `@exit` passes whether
  /// or not [connection] has authenticated.
  static void validate(List<int> bytes, AtConnection connection) {
    // If connection is invalid, throws ConnectionInvalidException and closes the connection
    if (connection.isInValid()) {
      throw ConnectionInvalidException(
          'Connection is invalid, closing connection');
    }

    // Decode only the prefix we need to identify the verb and (optionally)
    // its subcommand. This avoids decoding the full buffer when the rest is
    // a value (the listener will decode the full buffer once when isEnd()).
    final prefixLen = bytes.length > _maxBytesForValidation
        ? _maxBytesForValidation
        : bytes.length;
    String command = _allowMalformedUtf8.convert(bytes, 0, prefixLen).trim();

    // `scan` and `monitor` are the two verbs whose arguments are
    // delimited by a space rather than `:`, so the verb-then-colon
    // split below can't parse them. Anchor the match to the start of
    // the command — `contains` would also match a `scan ` or
    // `monitor ` substring inside an `update` value, letting an
    // unauthenticated client bypass the auth check on `update`.
    if (command.startsWith('scan ') || command.startsWith('monitor ')) {
      return;
    }

    // NOTE only the whole, short command `@exit` passes, never a prefix.
    if (bytes.length < minBytesForValidation && command == '@exit') {
      return;
    }

    // First colon splits verb from the rest. For "verb:sub:value" we want
    // "verb" — indexOf + substring avoids allocating the split's List<String>.
    final firstColon = command.indexOf(':');
    final String rawVerb =
        (firstColon == -1 ? command : command.substring(0, firstColon)).trim();

    // The cross-server 'to:' verb is not in the published AtVerb enum, but is
    // always understood. Accept it as an unauthenticated first-verb (like
    // from:/scan:) so it reaches ToVerbHandler.
    if (rawVerb == 'to') {
      return;
    }

    // covers 2 cases:
    // - any junk with a ':' inside, where we would try to parse the verb
    // - from the firstOrNull call, any junk that looks nothing like a command is removed.
    //
    // this constraint also catches the junk > 64, which we'll catch before trying to parse the verb
    if (rawVerb.length > 64) {
      _refuseHttpRequest(command);
      throw InvalidSyntaxException(
          'Received verb with invalid length, closing connection.');
    }

    // what verb is this?
    final AtVerb? verb = AtVerb.tryParse(rawVerb);
    if (verb == null) {
      _refuseHttpRequest(command);
      String exMsg = 'Received invalid verb that does not match protocol spec';
      // NOTE finer, not warning: an unrecognised verb is routine, and not
      // something for an operator to act on.
      if (logger.isLoggable('finer')) {
        logger.finer('$exMsg. command:'
            ' ${sanitiseForLogging(command)}');
      }
      throw InvalidSyntaxException(exMsg);
    }

    // determine auth requirement - may be overridden if verb has subcommands
    bool requiresAuth = verb.requiresAuth;
    if (verb.hasSubcommands) {
      // Subcommand sits between the first and second colons.
      final secondColon = command.indexOf(':', firstColon + 1);
      String rawSubcommand = (secondColon == -1
              ? command.substring(firstColon + 1)
              : command.substring(firstColon + 1, secondColon))
          .trim();
      // NOTE enroll's parameters may follow its operation with no colon.
      if (verb == AtVerb.enroll) {
        rawSubcommand = _leadingLetters.stringMatch(rawSubcommand) ?? '';
      }
      final subcommand = Subcommand.tryParse(rawSubcommand);
      // NOTE enroll's only login-free operation is request.
      requiresAuth = verb == AtVerb.enroll
          ? subcommand != Subcommand.request
          : subcommand?.requiresAuth ?? verb.requiresAuth;
    }

    if (requiresAuth && !hasLoggedIn(connection.metaData)) {
      throw UnAuthenticatedException('Command cannot be executed without auth');
    }
  }
}
