import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'dart:collection';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/constants/wire_param_names.dart';
import 'package:at_secondary/src/verb/handler/abstract_update_verb_handler.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';

/// Handles `update:`, which writes a value and its metadata to the keystore.
/// Ex: `update:public:email@alice alice@atsign.com`
class UpdateVerbHandler extends AbstractUpdateVerbHandler {
  static Update update = Update();

  UpdateVerbHandler(
    super.keyStore,
    super.statsNotificationService,
    super.notificationManager,
    super.atSign,
  );

  @override
  CommandVerb get commandVerb => CommandVerb.update;

  @override
  Verb getVerb() {
    return update;
  }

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

      // NOTE the flat legacy credential is never written; the value is
      // redirected into the `primary` enrollment.
      if (canonicalAtKey(updatePreProcessResult.atKey) ==
          AtConstants.atPkamPublicKey) {
        await AtSecondaryServerImpl.getInstance()
            .enrollmentManager
            .installLegacyKeyIntoPrimary(updatePreProcessResult.atData.data!);
        response.data = '-1';
        return;
      }

      var result = await markingKeyHolder(
          updatePreProcessResult,
          atConnection.metaData as InboundConnectionMetadata,
          () => keepingApskLinks(
              updatePreProcessResult,
              () => keyStore.put(
                    updatePreProcessResult.atKey,
                    updatePreProcessResult.atData,
                    skipCommit: verbParams[WireParams.noCommit] != null,
                    assertedTimestamps:
                        updatePreProcessResult.assertedTimestamps,
                  )));
      response.data = result?.toString();

      await super.notifyAfterStore(verbParams, updateParams,
          updatePreProcessResult);
    });
  }
}
