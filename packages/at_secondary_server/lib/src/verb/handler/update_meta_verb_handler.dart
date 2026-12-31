import 'dart:collection';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/constants/wire_param_names.dart';
import 'package:at_secondary/src/verb/handler/abstract_update_verb_handler.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_server_spec/at_server_spec.dart';

class UpdateMetaVerbHandler extends AbstractUpdateVerbHandler {
  static UpdateMeta updateMeta = UpdateMeta();

  UpdateMetaVerbHandler(
    super.keyStore,
    super.statsNotificationService,
    super.notificationManager,
    super.atSign,
  );

  @override
  CommandVerb get commandVerb => CommandVerb.updateMeta;

  @override
  Verb getVerb() => updateMeta;

  @override
  Future<void> processVerb(
      Response response,
      HashMap<String, String?> verbParams,
      InboundConnection atConnection) async {
    UpdateParams updateParams = getUpdateParams(verbParams);

    await notificationManager.recordLocks.protect(getDataStoreKey(updateParams),
        () async {
      var updatePreProcessResult = await super.preProcess(
        response,
        verbParams,
        updateParams,
        atConnection,
      );

      // update the key in data store. The :nc flag maps to skipCommit
      // (write no commit entry AND purge the key's existing one, so the
      // response is -1); asserted timestamps — the request's own plus the
      // silent-write expiry carry — are stored faithfully.
      logger.finer(
          'calling keyValueStore.putMeta(${updatePreProcessResult.atKey}, ${updatePreProcessResult.atData.metaData!}');
      var result = await keepingApskLinks(
          updatePreProcessResult,
          () => keyStore.putMeta(
                updatePreProcessResult.atKey,
                updatePreProcessResult.atData.metaData!,
                skipCommit: verbParams[WireParams.noCommit] != null,
                assertedTimestamps: updatePreProcessResult.assertedTimestamps,
              ));
      response.data = result?.toString();

      // Queue the auto-notification from the STORED record, after the
      // write — see notifyAfterStore.
      await super.notifyAfterStore(verbParams, updateParams,
          updatePreProcessResult);
    });
  }
}
