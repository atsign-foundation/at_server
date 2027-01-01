import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/notification/stats_notification_service.dart';
import 'package:at_secondary/src/verb/handler/abstract_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart';

/// Responsible for sending the latest commitId to the StatsNotificationService.
/// The verbHandlers responsible for generating change in keystore should extend this
/// verbHandler to write the commitId to SDK.
abstract class ChangeVerbHandler extends AbstractVerbHandler {
  final StatsNotificationService statsNotificationService;
  ChangeVerbHandler(super.keyStore, this.statsNotificationService);

  /// Whether [response], this handler's answer to a command, reports a change.
  bool isChange(Response response) =>
      !response.isError && response.data != null;

  /// Writes the monitor connections a stats frame for the change [response]
  /// reports.
  Future<void> announce(Response response) =>
      statsNotificationService.writeStatsToMonitor(
          latestCommitID: response.data, operationType: getVerb().name());

  /// Writes the answer, then announces the change it reports, if it does.
  @override
  Future<void> writeAnswer(InboundConnection atConnection, Response response,
      {required bool thenClose}) async {
    await super.writeAnswer(atConnection, response, thenClose: thenClose);
    if (isChange(response)) {
      await announce(response);
    }
  }
}
