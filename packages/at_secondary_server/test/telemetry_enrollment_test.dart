import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/enroll/enroll_datastore_value.dart';
import 'package:at_secondary/src/enroll/enrollment_manager.dart';
import 'package:at_secondary/src/telemetry/enrollment_telemetry.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_telemetry/at_telemetry.dart';
import 'package:test/test.dart';

import 'enrollment_test_utils.dart';
import 'telemetry_test_support.dart';
import 'test_utils.dart';

/// Catalogue: features/telemetry/enrollment_events.feature
void main() {
  const String approved = 'atsign.atserver.enrollment.approved';
  const String revoked = 'atsign.atserver.enrollment.revoked';
  const String unrevoked = 'atsign.atserver.enrollment.unrevoked';
  const String primary = EnrollmentManager.primaryEnrollmentId;
  late RecordingExporter exporter;
  late ETU etu;

  setUpAll(() async {
    await verbTestsSetUpAll();
  });

  setUp(() async {
    await verbTestsSetUp();
    exporter = RecordingExporter();
    enableRecording(serverTelemetry, exporter);
    etu = ETU();
  });

  tearDown(() async {
    await verbTestsTearDown();
  });

  Future<List<List<Object?>>> events() async {
    await pumpEventQueue();
    return <List<Object?>>[
      for (final AtTelemetryLogRecord record in exporter.records)
        if (record.eventName?.startsWith('atsign.atserver.enrollment.') ??
            false)
          <Object?>[record.eventName, record.attributes],
    ];
  }

  Future<void> forget() async {
    await pumpEventQueue();
    exporter.records.clear();
  }

  Future<String> pending(String device, Map<String, String> namespaces) =>
      etu.createPendingEnrollment(
          appName: 'chat',
          deviceName: device,
          namespaces: namespaces,
          apkamKeysExpiryDuration: null);

  Future<void> approve(String by, String id) async {
    inboundConnection.metaData.authType = AuthType.apkam;
    await etu.approveEnrollment(by, id);
  }

  Future<void> revoke(String by, String id) async {
    inboundConnection.metaData.authType = AuthType.apkam;
    await etu.revokeEnrollment(by, id);
  }

  Future<void> unrevoke(String by, String id) async {
    inboundConnection.metaData.authType = AuthType.apkam;
    await etu.unrevokeEnrollment(by, id);
  }

  Future<String> retrofit(String predecessorId) async {
    final EnrollParams params = EnrollParams()
      ..appName = 'chat'
      ..deviceName = 'phone-2'
      ..apkamPublicKey = 'successor apkam public key';
    inboundConnection.metaData
      ..isAuthenticated = true
      ..authType = AuthType.apkam
      ..sessionID = DateTime.now().millisecondsSinceEpoch.toString()
      ..enrollmentId = predecessorId;
    final Response response = Response();
    await etu.evh.processVerb(
        response,
        getVerbParam(
            VerbSyntax.enroll, 'enroll:request:${jsonEncode(params.toJson())}'),
        inboundConnection);
    final Map<String, Object?> body =
        jsonDecode(response.data!) as Map<String, Object?>;
    expect(body['status'], 'approved', reason: 'precondition');
    return body['enrollmentId']! as String;
  }

  Future<void> storePrimary(String key, EnrollmentStatus status) async {
    final EnrollDataStoreValue value =
        EnrollDataStoreValue('s', primary, primary, key)
          ..namespaces = <String, String>{'*': 'rw', '__manage': 'rw'}
          ..approval = EnrollApproval(status.name);
    await enMgr.put(
        primary,
        AtData()
          ..data = jsonEncode(value.toJson())
          ..metaData = (AtMetaData()..ttl = 0),
        status);
  }

  test(
      'Given a CRAM connection, when its enroll:request is approved on the spot, then enrollment.approved carries no by',
      () async {
    await etu.init();

    expect(await events(), [
      [
        approved,
        {'atsign.enrollment.id': etu.primaryEnId}
      ],
    ]);
  });

  group('Given @alice holds a fully privileged enrollment', () {
    setUp(() async {
      await etu.init();
      await forget();
    });

    test(
        'Given a pending enrollment e1, when the fully privileged enrollment approves it by APKAM, then enrollment.approved names e1 and its approver',
        () async {
      final String e1 = await pending('phone', {'wavi': 'rw'});

      await approve(etu.primaryEnId, e1);

      expect(await events(), [
        [
          approved,
          {
            'atsign.enrollment.id': e1,
            'atsign.enrollment.by': etu.primaryEnId,
          }
        ],
      ]);
    });

    test(
        'Given a CRAM connection that carries an enrollment id, when it approves e1, then enrollment.approved carries no by',
        () async {
      final String e1 = await pending('phone', {'wavi': 'rw'});
      inboundConnection.metaData.authType = AuthType.cram;

      await etu.approveEnrollment(etu.primaryEnId, e1);

      expect(await events(), [
        [
          approved,
          {'atsign.enrollment.id': e1}
        ],
      ]);
    });

    test(
        'Given e1 approved e2, when e1 is revoked, then e2 is reported revoked by cascade from e1, before e1',
        () async {
      final String e1 =
          await pending('tablet', {'wavi': 'rw', '__manage': 'rw'});
      await approve(etu.primaryEnId, e1);
      final String e2 = await pending('phone', {'wavi': 'rw'});
      await approve(e1, e2);
      await forget();

      await revoke(etu.primaryEnId, e1);

      expect(await events(), [
        [
          revoked,
          {
            'atsign.enrollment.id': e2,
            'atsign.enrollment.by': etu.primaryEnId,
            'atsign.enrollment.cascaded_from': e1,
          }
        ],
        [
          revoked,
          {
            'atsign.enrollment.id': e1,
            'atsign.enrollment.by': etu.primaryEnId,
          }
        ],
      ]);
    });

    test(
        'Given a revoked enrollment e1, when it is unrevoked, then enrollment.unrevoked names e1 and who unrevoked it',
        () async {
      final String e1 = await pending('phone', {'wavi': 'rw'});
      await approve(etu.primaryEnId, e1);
      await revoke(etu.primaryEnId, e1);
      await forget();

      await unrevoke(etu.primaryEnId, e1);

      expect(await events(), [
        [
          unrevoked,
          {
            'atsign.enrollment.id': e1,
            'atsign.enrollment.by': etu.primaryEnId,
          }
        ],
      ]);
    });

    test(
        'Given a pending enrollment e1, when it is requested and then denied, then no enrollment event is sent',
        () async {
      final String e1 = await pending('phone', {'wavi': 'rw'});
      inboundConnection.metaData.authType = AuthType.apkam;

      await etu.denyEnrollment(etu.primaryEnId, e1);

      expect(await events(), isEmpty);
    });

    test(
        'Given e1 retrofits itself as s, when s first authenticates, then s is reported approved by e1 and e1 revoked by s',
        () async {
      final String e1 = await pending('phone', {'wavi': 'rw'});
      await approve(etu.primaryEnId, e1);
      await forget();

      final String s = await retrofit(e1);
      await enMgr.settlePredecessorOnFirstAuth(s);

      expect(await events(), [
        [
          approved,
          {'atsign.enrollment.id': s, 'atsign.enrollment.by': e1}
        ],
        [
          revoked,
          {'atsign.enrollment.id': e1, 'atsign.enrollment.by': s}
        ],
      ]);
    });
  });

  test(
      'Given a flat legacy credential, when a legacy pkam mints primary from it, then enrollment.approved names primary with no by',
      () async {
    await legacyPkam(DummyInboundConnection());

    expect(await events(), [
      [
        approved,
        {'atsign.enrollment.id': primary}
      ],
    ]);
  });

  for (final (String what, String key) in [
    ('the key it already holds', 'KEYAAAAA'),
    ('a new key', 'SECONDKEYAAA'),
  ]) {
    test(
        'Given a revoked primary, when a CRAM install of $what reinstates it, then enrollment.unrevoked names primary with no by',
        () async {
      await storePrimary('KEYAAAAA', EnrollmentStatus.revoked);

      await enMgr.installLegacyKeyIntoPrimary(key);

      expect(await events(), [
        [
          unrevoked,
          {'atsign.enrollment.id': primary}
        ],
      ]);
    });
  }

  test(
      'Given an approved primary, when a CRAM install rotates it onto a new key, then no enrollment event is sent',
      () async {
    await storePrimary('KEYAAAAA', EnrollmentStatus.approved);

    await enMgr.installLegacyKeyIntoPrimary('SECONDKEYAAA');

    expect(await events(), isEmpty);
  });

  for (final (String what, InboundConnectionMetadata md, String? by) in [
    (
      'authenticated by APKAM as e1',
      InboundConnectionMetadata()
        ..isAuthenticated = true
        ..authType = AuthType.apkam
        ..enrollmentId = 'e1',
      'e1'
    ),
    (
      'authenticated by legacy pkam, as primary',
      InboundConnectionMetadata()
        ..isAuthenticated = true
        ..authType = AuthType.pkamLegacy
        ..enrollmentId = primary,
      primary
    ),
    (
      'authenticated by CRAM and carrying e1 after enroll:request',
      InboundConnectionMetadata()
        ..isAuthenticated = true
        ..authType = AuthType.cram
        ..enrollmentId = 'e1',
      null
    ),
    (
      'that authenticated by APKAM as e1 and then failed a later pkam',
      InboundConnectionMetadata()
        ..isAuthenticated = false
        ..authType = AuthType.apkam
        ..enrollmentId = 'e1',
      null
    ),
    (
      'authenticated by pol as @bob',
      InboundConnectionMetadata()
        ..isPolAuthenticated = true
        ..fromAtSign = '@bob'.toAtsign(),
      null
    ),
    (
      'authenticated by APKAM with an empty enrollment id',
      InboundConnectionMetadata()
        ..isAuthenticated = true
        ..authType = AuthType.apkam
        ..enrollmentId = '',
      null
    ),
  ]) {
    test(
        'Given a connection $what, when it acts on an enrollment, then by is ${by ?? 'left out'}',
        () {
      expect(EnrollmentTelemetry.actorOf(md), by);
    });
  }

  test(
      "Given the atServer's telemetry is on, when the enrollment manager it builds reports e1 approved, then the event goes out through the atServer's telemetry",
      () async {
    final RecordingExporter serverExporter = RecordingExporter();
    enableRecording(atServer.telemetry, serverExporter);
    addTearDown(atServer.telemetry.shutdown);

    atServer.newEnrollmentManager().telemetry.approved('e1', by: null);
    await pumpEventQueue();

    expect(<List<Object?>>[
      for (final AtTelemetryLogRecord record in serverExporter.records)
        if (record.eventName == approved)
          <Object?>[record.eventName, record.attributes],
    ], [
      [
        approved,
        {'atsign.enrollment.id': 'e1'}
      ],
    ]);
  });

  test('Nothing is sent while telemetry is off', () async {
    await serverTelemetry.shutdown();
    exporter.records.clear();

    await etu.init();
    final String e1 = await pending('phone', {'wavi': 'rw'});
    await approve(etu.primaryEnId, e1);
    await revoke(etu.primaryEnId, e1);
    await unrevoke(etu.primaryEnId, e1);
    await pumpEventQueue();

    expect(exporter.records, isEmpty);
  });
}
