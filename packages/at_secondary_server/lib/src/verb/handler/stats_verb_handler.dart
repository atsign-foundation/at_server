// ignore_for_file: constant_identifier_names

import 'dart:collection';
import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/enroll/enroll_datastore_value.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_secondary/src/verb/handler/sync_progressive_verb_handler.dart';
import 'package:at_secondary/src/verb/metrics/metrics_impl.dart';
import 'package:at_secondary/src/verb/metrics/metrics_provider.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';

// StatsVerbHandler class is used to process stats verb
// Stats verb will return all the possible keys you can lookup
//Ex: stats\n
enum Metric {
  INBOUND,
  OUTBOUND,
  LASTCOMMIT,
  SECONDARY_STORAGE_SIZE,
  MOST_VISITED_ATSIGN,
  MOST_VISITED_ATKEYS,
  SECONDARY_SERVER_VERSION,
  LAST_LOGGEDIN_DATETIME,
  DISK_SIZE,
  LAST_AUTH_TIME,
  NOTIFICATION_COUNT,
  COMMIT_LOG_COMPACTION,
  ACCESS_lOG_COMPACTION,
  NOTIFICATION_COMPACTION,
  LATEST_COMMIT_ENTRY_OF_EACH_KEY,
  INBOUND_SUMMARY,
  INBOUND_DETAILED,
}

final Map statsMap = {
  '1': Metric.INBOUND,
  '2': Metric.OUTBOUND,
  '3': Metric.LASTCOMMIT,
  '4': Metric.SECONDARY_STORAGE_SIZE,
  '5': Metric.MOST_VISITED_ATSIGN,
  '6': Metric.MOST_VISITED_ATKEYS,
  '7': Metric.SECONDARY_SERVER_VERSION,
  '8': Metric.LAST_LOGGEDIN_DATETIME,
  '9': Metric.DISK_SIZE,
  '10': Metric.LAST_AUTH_TIME,
  '11': Metric.NOTIFICATION_COUNT,
  '12': Metric.COMMIT_LOG_COMPACTION,
  '13': Metric.ACCESS_lOG_COMPACTION,
  '14': Metric.NOTIFICATION_COMPACTION,
  '15': Metric.LATEST_COMMIT_ENTRY_OF_EACH_KEY,
  '16': Metric.INBOUND_SUMMARY,
  '17': Metric.INBOUND_DETAILED,
};

class StatsVerbHandler extends AbstractVerbHandler {
  /// The stats an enrollment that does not hold `*` may read.
  static const Set<String> _statsForEveryEnrollment = {'3', '7'};

  AtSecondaryServerImpl atServer = AtSecondaryServerImpl.getInstance();
  static Stats stats = Stats();

  MetricProvider getProvider(Metric metric) {
    switch (metric) {
      case Metric.INBOUND:
        return InboundMetricImpl(atServer);
      case Metric.OUTBOUND:
        return OutBoundMetricImpl(atServer);
      case Metric.LASTCOMMIT:
        return LastCommitIDMetricImpl(atServer);
      case Metric.SECONDARY_STORAGE_SIZE:
        return SecondaryStorageMetricImpl(atServer);
      case Metric.MOST_VISITED_ATSIGN:
        return MostVisitedAtSignMetricImpl(atServer);
      case Metric.MOST_VISITED_ATKEYS:
        return MostVisitedAtKeyMetricImpl(atServer);
      case Metric.SECONDARY_SERVER_VERSION:
        return SecondaryServerVersion(atServer);
      case Metric.LAST_LOGGEDIN_DATETIME:
        return LastLoggedInDatetimeMetricImpl(atServer);
      case Metric.DISK_SIZE:
        return DiskSizeMetricImpl(atServer);
      case Metric.LAST_AUTH_TIME:
        return LastPkamMetricImpl(atServer);
      case Metric.NOTIFICATION_COUNT:
        return NotificationsMetricImpl(atServer);
      case Metric.COMMIT_LOG_COMPACTION:
        return CommitLogCompactionStats(atServer);
      case Metric.ACCESS_lOG_COMPACTION:
        return AccessLogCompactionStats(atServer);
      case Metric.NOTIFICATION_COMPACTION:
        return NotificationCompactionStats(atServer);
      case Metric.LATEST_COMMIT_ENTRY_OF_EACH_KEY:
        return LatestCommitEntryOfEachKey(atServer);
      case Metric.INBOUND_SUMMARY:
        return InboundSummaryMetricImpl(atServer);
      case Metric.INBOUND_DETAILED:
        return InboundDetailedMetricImpl(atServer);
    }
  }

  StatsVerbHandler(super.keyStore);

  @override
  CommandVerb get commandVerb => CommandVerb.stats;

  // Method to return Instance of verb belongs to this VerbHandler
  @override
  Verb getVerb() {
    return stats;
  }

  /// Adds stat [id] to [result]. For stat 3, [admits] is the rule `sync:from`
  /// admits entries for this connection by, or null when it lets every key
  /// through.
  Future<void> addStatToResult(id, result,
      {String? regex, bool Function(String atKey)? admits}) async {
    logger.info('addStatToResult for id : $id, regex: $regex');
    Metric metric = metricById(id);
    MetricProvider provider = getProvider(metric);
    dynamic value;
    if (id == '3') {
      final lastCommitId = provider as LastCommitIDMetricImpl;
      value = admits == null
          ? await lastCommitId.getMetrics()
          : await lastCommitId.highestAdmitted(admits);
    } else if (id == '15' && regex != null) {
      value = await provider.getMetrics(regex: regex);
    } else {
      value = await provider.getMetrics();
    }
    var stat = Stat(id, provider.getName(), value);
    result.add(jsonEncode(stat));
  }

  // Method which will process stats Verb
  // This will process given verb and write response to response object
  // Input : Response, verbParams, AtConnection
  @override
  Future<void> processVerb(
      Response response,
      HashMap<String, String?> verbParams,
      InboundConnection atConnection) async {
    var statID = verbParams[AtConstants.statId];
    final String? regex = verbParams[AtConstants.regex];
    logger.finer('In statsVerbHandler statID : $statID, regex : $regex');
    var result = [];
    final metadata = atConnection.metaData as InboundConnectionMetadata;
    final String? enrollmentId = metadata.enrollmentId;
    final bool cram = AbstractVerbHandler.isCramConnection(metadata);
    final EnrollDataStoreValue? enroll = (cram || enrollmentId == null)
        ? null
        : await resolveEnrollment(enrollmentId);
    final bool readsEveryStat = cram ||
        (enroll?.namespaces.containsKey(EnrollmentConstants.allNamespaces) ??
            false);
    final Set<String> statsList = statID != null
        ? getStatsIDSet(statID)
        : readsEveryStat
            ? {...statsMap.keys}
            : _statsForEveryEnrollment;
    // NOTE every id is looked up before the grants are applied, so an id that
    // is not a stat answers AT0003 on any connection.
    statsList.forEach(metricById);
    if (!readsEveryStat && !_statsForEveryEnrollment.containsAll(statsList)) {
      throw UnAuthorizedException('Connection with enrollment ID $enrollmentId'
          ' is not authorized to read stats other than 3 and 7');
    }
    final sync =
        SyncProgressiveVerbHandler(keyStore, commitLog: atServer.commitLog);
    final bool Function(String atKey)? admits =
        _filtersNothing(regex, readsEveryStat: readsEveryStat)
            ? null
            : (atKey) => sync.admits(atKey,
                regex: regex,
                enroll: enroll,
                enrollmentId: enrollmentId,
                cram: cram);
    //Iterate through stats_id_list
    await Future.forEach(
        statsList,
        (dynamic element) =>
            addStatToResult(element, result, regex: regex, admits: admits));
    // Create response json
    var responseJson = result.toString();
    response.data = responseJson;
  }

  /// Whether a request with [regex], on a CRAM connection or an enrollment
  /// holding `*` ([readsEveryStat]), lets every key through. `stats:3` then answers the commit
  /// log's own last commit id, which purging the newest entry does not
  /// lower, rather than the highest id still present.
  static bool _filtersNothing(String? regex, {required bool readsEveryStat}) =>
      readsEveryStat && (regex == null || regex.isEmpty || regex == '.*');

  // get Metric based on ID
  Metric metricById(String key) {
    //use map and get name based on ID
    if (statsMap.containsKey(key)) {
      return statsMap[key];
    } else {
      throw InvalidSyntaxException('No metric with ID $key');
    }
  }

  // Method to get stat ID set form input
  // create set using comma separated ID's. duplicates not allowed
  Set<String> getStatsIDSet(String statID) {
    var statIDList = statID.split(',');
    var statIDSet = statIDList.toSet();
    return statIDSet;
  }
}

// Stat class is for individual metric
class Stat {
  dynamic id;
  dynamic name;
  dynamic value;

  Stat(this.id, this.name, this.value);

  Map toJson() => {'id': id, 'name': name, 'value': value};
}
