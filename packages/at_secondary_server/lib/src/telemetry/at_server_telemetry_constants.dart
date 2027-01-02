const String atServerServiceName = 'at_secondary_server';
const String atServerTelemetryEventPrefix = 'atsign.atserver';

// events
const String atServerStartedEventName =
    '$atServerTelemetryEventPrefix.lifecycle.started';
const String atServerHeartbeatEventName =
    '$atServerTelemetryEventPrefix.lifecycle.heartbeat';
const String atServerStoppedEventName =
    '$atServerTelemetryEventPrefix.lifecycle.stopped';
const String atServerNotificationDeliveredEventName =
    '$atServerTelemetryEventPrefix.notification.delivered';
const String atServerNotificationExpiredEventName =
    '$atServerTelemetryEventPrefix.notification.expired';
const String atServerNotificationErrorEventName =
    '$atServerTelemetryEventPrefix.notification.error';
const String atServerNotificationRefusedEventName =
    '$atServerTelemetryEventPrefix.notification.refused';
const String atServerNotificationReceivedEventName =
    '$atServerTelemetryEventPrefix.notification.received';
const String atServerEnrollmentApprovedEventName =
    '$atServerTelemetryEventPrefix.enrollment.approved';
const String atServerEnrollmentRevokedEventName =
    '$atServerTelemetryEventPrefix.enrollment.revoked';
const String atServerEnrollmentUnrevokedEventName =
    '$atServerTelemetryEventPrefix.enrollment.unrevoked';

// attributes
const String notificationFromAttribute = 'atsign.notification.from';
const String notificationToAttribute = 'atsign.notification.to';
const String notificationPushCountAttribute = 'atsign.notification.push_count';
const String notificationPushedToAttribute = 'atsign.notification.pushed_to';
const String connectedEnrollmentCountAttribute =
    'atsign.atserver.connected_enrollment_count';
const String connectedEnrollmentsAttribute =
    'atsign.atserver.connected_enrollments';
const String connectionCountAttribute = 'atsign.connection.count';
const String enrollmentAppNameAttribute = 'atsign.enrollment.app_name';
const String enrollmentManageAttribute = 'atsign.enrollment.manage';
const String enrollmentByAttribute = 'atsign.enrollment.by';
const String enrollmentCascadedFromAttribute =
    'atsign.enrollment.cascaded_from';
