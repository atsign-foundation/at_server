import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/connection/inbound/dummy_inbound_connection.dart';
import 'package:at_secondary/src/connection/inbound/inbound_connection_metadata.dart';
import 'package:at_secondary/src/enroll/enroll_datastore_value.dart';
import 'package:at_secondary/src/enroll/enrollment_manager.dart';
import 'package:at_secondary/src/telemetry/enrollment_telemetry.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:at_secondary/src/verb/handler/enroll_verb_handler.dart';
import 'package:at_server_spec/at_server_spec.dart';
import 'package:at_telemetry/at_telemetry.dart';
import 'package:test/test.dart';

import 'enrollment_test_utils.dart';
import 'failing_put_key_store.dart';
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
      ..apkamPublicKey = 'successor apkam public key'
      ..signingAlgo = 'mldsa65';
    inboundConnection.metaData
      ..isAuthenticated = true
      ..authType = AuthType.apkam
      ..sessionID = DateTime.now().millisecondsSinceEpoch.toString()
      ..enrollmentId = predecessorId;
    final Response response = Response();
    await etu.evh.processVerb(
        response,
        getVerbParam(
            'enroll:request:${jsonEncode(params.toJson())}'),
        inboundConnection);
    final Map<String, Object?> body =
        jsonDecode(response.data!) as Map<String, Object?>;
    expect(body['status'], 'approved', reason: 'precondition');
    return body['enrollmentId']! as String;
  }

  Future<String> enrollmentIn(EnrollmentStatus status) async {
    final String e1 = await pending('phone', {'wavi': 'rw'});
    if (status == EnrollmentStatus.pending) {
      return e1;
    }
    await approve(etu.primaryEnId, e1);
    if (status == EnrollmentStatus.revoked) {
      await revoke(etu.primaryEnId, e1);
    }
    return e1;
  }

  Future<String?> stateOf(String id) async {
    final AtData? record;
    try {
      record = await keyValueStore.get(enMgr.buildEnrollmentKey(id));
    } on KeyNotFoundException {
      return null;
    }
    return EnrollDataStoreValue.fromJson(jsonDecode(record!.data!))
        .approval
        ?.state;
  }

  FailingPutKeyStore failingHandlerStore() {
    final FailingPutKeyStore store = FailingPutKeyStore(keyValueStore);
    etu.evh = EnrollVerbHandler(
        store,
        EnrollmentManager(store, alice,
            telemetry: EnrollmentTelemetry(serverTelemetry)),
        notificationManager);
    return store;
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
        'Given a CRAM connection that carries an enrollment id, when it revokes e1, whose approval cascaded to e2, then neither enrollment.revoked carries by',
        () async {
      final String e1 =
          await pending('tablet', {'wavi': 'rw', '__manage': 'rw'});
      await approve(etu.primaryEnId, e1);
      final String e2 = await pending('phone', {'wavi': 'rw'});
      await approve(e1, e2);
      await forget();
      inboundConnection.metaData.authType = AuthType.cram;

      await etu.revokeEnrollment(etu.primaryEnId, e1);

      expect(await events(), [
        [
          revoked,
          {
            'atsign.enrollment.id': e2,
            'atsign.enrollment.cascaded_from': e1,
          }
        ],
        [
          revoked,
          {'atsign.enrollment.id': e1}
        ],
      ]);
    });

    test(
        'Given a CRAM connection that carries an enrollment id, when it unrevokes e1, then enrollment.unrevoked carries no by',
        () async {
      final String e1 = await enrollmentIn(EnrollmentStatus.revoked);
      await forget();
      inboundConnection.metaData.authType = AuthType.cram;

      await etu.unrevokeEnrollment(etu.primaryEnId, e1);

      expect(await events(), [
        [
          unrevoked,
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
        'Given e1 approved e2 and e3, when a revoke of e1 fails writing the second of them and is re-run, then each is reported revoked once, by the run that wrote it',
        () async {
      final String e1 =
          await pending('tablet', {'wavi': 'rw', '__manage': 'rw'});
      await approve(etu.primaryEnId, e1);
      final String e2 = await pending('phone', {'wavi': 'rw'});
      await approve(e1, e2);
      final String e3 = await pending('watch', {'wavi': 'rw'});
      await approve(e1, e3);
      final List<String> cascade = (await enMgr.descendantsOf(e1)).toList();
      expect(cascade, unorderedEquals([e2, e3]), reason: 'precondition');
      final FailingPutKeyStore store = failingHandlerStore()
        ..failingPuts.add(enMgr.buildEnrollmentKey(cascade[1]));
      await forget();

      await expectLater(
          revoke(etu.primaryEnId, e1), throwsA(isA<DataStoreException>()));

      expect(await stateOf(cascade[0]), 'revoked',
          reason: 'control: the failed run wrote the first');
      expect(await stateOf(cascade[1]), 'approved',
          reason: 'control: and not the second');
      expect(await events(), [
        [
          revoked,
          {
            'atsign.enrollment.id': cascade[0],
            'atsign.enrollment.by': etu.primaryEnId,
            'atsign.enrollment.cascaded_from': e1,
          }
        ],
      ]);

      store.failingPuts.clear();
      await forget();
      await revoke(etu.primaryEnId, e1);

      expect(await events(), [
        [
          revoked,
          {
            'atsign.enrollment.id': cascade[1],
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

    for (final (
          String act,
          EnrollmentStatus from,
          Future<void> Function(String, String) acts
        ) in [
      ('approves', EnrollmentStatus.pending, approve),
      ('revokes', EnrollmentStatus.approved, revoke),
      ('unrevokes', EnrollmentStatus.revoked, unrevoke),
    ]) {
      test(
          'Given e1 is ${from.name}, when the fully privileged enrollment $act it and the write of its record fails, then no enrollment event is sent',
          () async {
        final String e1 = await enrollmentIn(from);
        failingHandlerStore().failingPuts.add(enMgr.buildEnrollmentKey(e1));
        await forget();

        await expectLater(
            acts(etu.primaryEnId, e1), throwsA(isA<DataStoreException>()));

        expect(await stateOf(e1), from.name,
            reason: 'control: the record was not written');
        expect(await events(), isEmpty);
      });
    }

    for (final (
          String act,
          EnrollmentStatus already,
          Future<void> Function(String, String) acts
        ) in [
      ('approves', EnrollmentStatus.approved, approve),
      ('revokes', EnrollmentStatus.revoked, revoke),
      ('unrevokes', EnrollmentStatus.approved, unrevoke),
    ]) {
      test(
          'Given e1 is already ${already.name}, when the fully privileged enrollment $act it, then the act is refused and no enrollment event is sent',
          () async {
        final String e1 = await enrollmentIn(already);
        await forget();

        await expectLater(
            acts(etu.primaryEnId, e1), throwsA(isA<IllegalStateException>()));

        expect(await events(), isEmpty);
      });
    }

    test(
        'Given a pending enrollment e1, when it is requested and then denied, then no enrollment event is sent',
        () async {
      final String e1 = await pending('phone', {'wavi': 'rw'});
      inboundConnection.metaData.authType = AuthType.apkam;

      await etu.denyEnrollment(etu.primaryEnId, e1);

      expect(await events(), isEmpty);
    });

    test(
        'A retrofit reports its successor approved and nothing about its predecessor',
        () async {
      final String e1 = await pending('phone', {'wavi': 'rw'});
      await approve(etu.primaryEnId, e1);
      await forget();

      final String s = await retrofit(e1);
      await enMgr.stampFirstAuthentication(s);
      expect((await enMgr.getEnrollmentById(s)).predecessorSettledAt, isNotNull,
          reason: 'precondition: s has first authenticated');

      expect(await events(), [
        [
          approved,
          {'atsign.enrollment.id': s, 'atsign.enrollment.by': e1}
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

  for (final (String what, String key) in [
    ('rotates it onto a new key', 'SECONDKEYAAA'),
    ('installs the key it already holds', 'KEYAAAAA'),
  ]) {
    test(
        'Given an approved primary, when a CRAM install $what, then no enrollment event is sent',
        () async {
      await storePrimary('KEYAAAAA', EnrollmentStatus.approved);

      await enMgr.installLegacyKeyIntoPrimary(key);

      expect(await events(), isEmpty);
    });
  }

  for (final (String what, EnrollmentStatus? stored, String key) in [
    ('mints primary', null, 'KEYAAAAA'),
    (
      'reinstates a revoked primary on the key it holds',
      EnrollmentStatus.revoked,
      'KEYAAAAA'
    ),
    (
      'reinstates a revoked primary on a new key',
      EnrollmentStatus.revoked,
      'SECONDKEYAAA'
    ),
  ]) {
    test(
        'Given a CRAM install that $what, when the write of primary fails, then no enrollment event is sent',
        () async {
      if (stored != null) {
        await storePrimary('KEYAAAAA', stored);
      }
      final FailingPutKeyStore store = FailingPutKeyStore(keyValueStore)
        ..failingPuts.add(enMgr.buildEnrollmentKey(primary));
      final EnrollmentManager manager = EnrollmentManager(store, alice,
          telemetry: EnrollmentTelemetry(serverTelemetry));
      await forget();

      await expectLater(manager.installLegacyKeyIntoPrimary(key),
          throwsA(isA<DataStoreException>()));

      expect(await stateOf(primary), stored?.name,
          reason: 'control: primary was not written');
      expect(await events(), isEmpty);
    });
  }

  test(
      'Given a revoked primary, when a legacy pkam absorbs a flat key it does not hold, then primary rotates onto it, stays revoked, and no enrollment event is sent',
      () async {
    await storePrimary('KEYAAAAA', EnrollmentStatus.revoked);
    await keyValueStore.put(
        AtConstants.atPkamPublicKey, AtData()..data = 'SECONDKEYAAA',
        skipCommit: true);

    expect(await enMgr.absorbFlatKeyIntoPrimary(), isTrue,
        reason: 'precondition');

    final EnrollDataStoreValue? rotated = await enMgr.primaryEnrollment();
    expect(rotated?.apkamPublicKey, 'SECONDKEYAAA',
        reason: 'control: primary rotated');
    expect(rotated?.approval?.state, EnrollmentStatus.revoked.name,
        reason: 'control: and stayed revoked');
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
      'Given a connection that authenticated by APKAM as e1 and is no longer '
      'authenticated, when it acts on an enrollment, then by is left out', () {
    final InboundConnectionMetadata md = InboundConnectionMetadata()
      ..isAuthenticated = false
      ..authType = AuthType.apkam
      ..enrollmentId = 'e1';

    expect(EnrollmentTelemetry.actorOf(md), isNull);
  });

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
