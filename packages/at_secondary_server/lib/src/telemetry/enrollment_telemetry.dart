import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_server_spec/at_server_spec.dart' show AuthType;
import 'package:at_telemetry/at_telemetry.dart';

import 'at_server_telemetry.dart';
import 'at_server_telemetry_constants.dart';

/// Reports when an enrollment is approved, revoked or unrevoked, through an
/// [AtServerTelemetry].
base class EnrollmentTelemetry {
  final AtServerTelemetry _telemetry;

  /// Reports through [telemetry], or nowhere when it is omitted.
  EnrollmentTelemetry([AtServerTelemetry? telemetry])
      : _telemetry = telemetry ?? AtServerTelemetry(heartbeatInterval: null);

  /// The enrollment the connection [md] proved with pkam, to report as
  /// `atsign.enrollment.by`: its APKAM enrollment, or `primary` for a legacy
  /// pkam.
  ///
  /// Null for a connection that is not authenticated, that authenticated by
  /// CRAM or pol, or that carries no enrollment id. A CRAM connection that
  /// ran `enroll:request` carries the new enrollment's id but is not that
  /// device, so it is not reported.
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

  /// Reports that [enrollmentId] became approved, [by] the enrollment that
  /// acted, or with no `by` when it is null.
  void approved(String enrollmentId, {required String? by}) =>
      _emit(atServerEnrollmentApprovedEventName, enrollmentId, by: by);

  /// Reports that [enrollmentId] became revoked, [by] the enrollment that
  /// acted, or with no `by` when it is null. [cascadedFrom] is the enrollment
  /// a revoke named, when [enrollmentId] was revoked by that revoke's cascade.
  void revoked(String enrollmentId,
          {required String? by, String? cascadedFrom}) =>
      _emit(atServerEnrollmentRevokedEventName, enrollmentId,
          by: by, cascadedFrom: cascadedFrom);

  /// Reports that the revoked [enrollmentId] became approved again, [by] the
  /// enrollment that acted, or with no `by` when it is null.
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
