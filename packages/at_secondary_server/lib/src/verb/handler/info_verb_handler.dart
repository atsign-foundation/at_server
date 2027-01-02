import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:at_commons/at_commons.dart' hide StringBuffer;
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/server/at_secondary_config.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_server_spec/at_verb_spec.dart';

import 'abstract_verb_handler.dart';

/// Handler for the 'info' verb. Usage of info verb is documented in at_server_spec/lib/src/verb/info.dart
class InfoVerbHandler extends AbstractVerbHandler {
  static Info infoVerb = Info();

  /// The features every form of `info` lists, each with the status this
  /// atServer gives it, in the shape the `Info` verb documents.
  static const features = [
    {
      'name': InfoFeature.notifyEph,
      'status': InfoFeatureStatus.ga,
      'description': 'eph: a notification no atServer stores',
    },
    {
      'name': InfoFeature.notifyEAtn,
      'status': InfoFeatureStatus.ga,
      'description': 'eAtn: a notification expiry the client sets',
    },
    {
      'name': InfoFeature.notifyAll,
      'status': InfoFeatureStatus.retired,
      'description': 'notify:all: send a notify to each recipient instead',
    },
    {
      'name': InfoFeature.notifyText,
      'status': InfoFeatureStatus.retired,
      'description': 'messageType:text: send a key notification instead',
    },
    {
      'name': InfoFeature.otpList,
      'status': InfoFeatureStatus.beta,
      'description': 'otp:list: the OTPs and the SPP a caller may manage',
    },
    {
      'name': InfoFeature.otpDelete,
      'status': InfoFeatureStatus.beta,
      'description': 'otp:delete: delete an OTP, or the SPP',
    },
    {
      'name': InfoFeature.updateExpect,
      'status': InfoFeatureStatus.ga,
      'description':
          'expect: an update stored only if the record is as expected',
    },
  ];
  static int? approximateStartTimeMillis;

  InfoVerbHandler(super.keyStore) {
    approximateStartTimeMillis ??= DateTime.now().millisecondsSinceEpoch;
  }

  @override
  CommandVerb get commandVerb => CommandVerb.info;

  @override
  Verb getVerb() => infoVerb;

  @override
  Future<void> processVerb(
      Response response,
      HashMap<String, String?> verbParams,
      InboundConnection atConnection) async {
    Map infoMap = {};
    InboundConnectionMetadata atConnectionMetadata = atConnection.metaData
        as InboundConnectionMetadata; // structure of what is returned is documented in the [Info] verb in at_server_spec

    infoMap['version'] = AtSecondaryConfig.secondaryServerVersion;
    infoMap['features'] = features;
    Duration uptime = Duration(
        milliseconds: DateTime.now().millisecondsSinceEpoch -
            approximateStartTimeMillis!);
    if (verbParams[paramFullCommandAsReceived] == 'info') {
      String uptimeAsWords = durationToWords(uptime);
      infoMap['uptimeAsWords'] = uptimeAsWords;
      if (atConnectionMetadata.isAuthenticated &&
          atConnectionMetadata.enrollmentId != null) {
        infoMap['apkam_metadata'] = await AtSecondaryServerImpl.getInstance()
            .enrollmentManager
            .getEnrollmentById(atConnectionMetadata.enrollmentId!);
      }
    } else {
      String subCommand = verbParams[paramFullCommandAsReceived]!.split(':')[1];
      switch (subCommand) {
        case 'brief':
          infoMap['uptimeAsMillis'] = uptime.inMilliseconds;
          break;
        case 'mtls':
          final File f = File(AtSecondaryConfig.certificateChainLocationMtls);
          if (f.existsSync()) {
            infoMap['mtls_fullchain'] = f.readAsStringSync();
          }
          break;
        case 'mtlsbrief':
          final File cert =
              File(AtSecondaryConfig.certificateChainLocationMtls);
          if (cert.existsSync()) {
            infoMap['mtls_fullchain_last_modified'] =
                cert.lastModifiedSync().toUtc().toIso8601String();
          }
          final File key = File(AtSecondaryConfig.privateKeyLocationMtls);
          if (key.existsSync()) {
            infoMap['mtls_privkey_last_modified'] =
                key.lastModifiedSync().toUtc().toIso8601String();
          }
          break;
      }
    }
    response.data = json.encode(infoMap);
  }

  String durationToWords(Duration uptime) {
    int uDays = uptime.inDays;
    int uHours = uptime.inHours.remainder(24);
    int uMins = uptime.inMinutes.remainder(60);
    int uSeconds = uptime.inSeconds.remainder(60);
    String uptimeAsWords = '${uDays > 0 ? '$uDays days ' : ''}'
        '${(uDays > 0 || uHours > 0) ? '$uHours hours ' : ''}'
        '${(uDays > 0 || uHours > 0 || uMins > 0) ? '$uMins minutes ' : ''}'
        '$uSeconds seconds';
    return uptimeAsWords;
  }
}
