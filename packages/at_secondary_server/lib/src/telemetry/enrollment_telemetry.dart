import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:at_telemetry/at_telemetry.dart';

import 'at_server_telemetry.dart';
import 'at_server_telemetry_constants.dart';

base class EnrollmentTelemetry {
  final AtServerTelemetry _telemetry;

  EnrollmentTelemetry([AtServerTelemetry? telemetry])
      : _telemetry = telemetry ?? AtServerTelemetry(heartbeatInterval: null);

  static String? actorOf(InboundConnectionMetadata md) {
    final String? id = md.enrollmentId;
    if (!md.isAuthenticated ||
        (md.authType != AuthType.apkam && md.authType != AuthType.pkamLegacy) ||
        id == null ||
        id.isEmpty) {
      return null;
    }
    return id;
  }

  void approved(String enrollmentId, {required String? by}) =>
      _emit(atServerEnrollmentApprovedEventName, enrollmentId, by: by);

  void revoked(String enrollmentId,
          {required String? by, String? cascadedFrom}) =>
      _emit(atServerEnrollmentRevokedEventName, enrollmentId,
          by: by, cascadedFrom: cascadedFrom);

  void unrevoked(String enrollmentId, {required String? by}) =>
      _emit(atServerEnrollmentUnrevokedEventName, enrollmentId, by: by);

  void _emit(String name, String enrollmentId,
      {required String? by, String? cascadedFrom}) {
    _telemetry.emitEvent(name, attributes: <String, Object?>{
      AtTelemetryAttributes.enrollmentId: enrollmentId,
      if (by != null) enrollmentByAttribute: by,
      if (cascadedFrom != null) enrollmentCascadedFromAttribute: cascadedFrom,
    });
  }
}
