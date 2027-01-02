import 'dart:async';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/gate/gate_store.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import '../test_utils.dart';

/// The gate's `local:` records, read back from each keystore backend.
void main() {
  final Atsign bob = '@bob'.toAtsign();
  final Atsign chuck = '@chuck'.toAtsign();
  final Atsign dave = '@dave'.toAtsign();

  /// 114 characters once encoded, the most that leaves room on Hive for the
  /// atSign's server authentication signing key.
  final Atsign longestInUtf7 = '@a${'\u263A' * 41}'.toAtsign();

  for (final AtPersistenceBackendId backend in [
    AtPersistenceBackendId.hive,
    AtPersistenceBackendId.sqlite
  ]) {
    group('Given a gate kept in the ${backend.name} keystore', () {
      late GateStore store;
      setUp(() async {
        await verbTestsSetUp(backend: backend);
        store = GateStore(keyValueStore, alice);
      });
      tearDown(() async => await verbTestsTearDown());

      test(
          'when nothing was written, then it reads back no default, no rule'
          ' and nobody admitted everywhere', () async {
        final GateRecords records = await store.load();
        expect(records.defaultMode, isNull);
        expect(records.entries, isEmpty);
        expect(records.admittedEverywhere, isEmpty);
      });

      test(
          'when it is read back, then its default, rules and atSign-wide set'
          ' are as written', () async {
        await store.putDefault(GateDefault.closed);
        await store.putEntry('chat', ClosedRule({bob}));
        await store.putEntry('sshnp', RecordedAdmissions({bob, chuck}));
        await store.putAdmittedEverywhere({dave});

        final GateRecords records = await store.load();
        expect(records.defaultMode, GateDefault.closed);
        expect(records.entries.keys.toSet(), {'chat', 'sshnp'});
        expect(records.entries['chat'], isA<ClosedRule>());
        expect(records.entries['chat']!.admitted, {bob});
        expect(records.entries['sshnp'], isA<RecordedAdmissions>());
        expect(records.entries['sshnp']!.admitted, {bob, chuck});
        expect(records.admittedEverywhere, {dave});
      });

      test('when its records are written, then none enters the commit log',
          () async {
        final int? before = atCommitLog.lastCommittedSequenceNumber();
        await store.putDefault(GateDefault.closed);
        await store.putEntry('chat', ClosedRule({bob}));
        await store.putAdmittedEverywhere({dave});
        expect(atCommitLog.lastCommittedSequenceNumber(), before);
      });

      test('when a rule is rewritten, then it reads back as rewritten',
          () async {
        await store.putEntry('chat', ClosedRule({bob}));
        await store.putEntry('chat', RecordedAdmissions({chuck}));
        final GateEntry entry = (await store.load()).entries['chat']!;
        expect(entry, isA<RecordedAdmissions>());
        expect(entry.admitted, {chuck});
      });

      test('when a gate is changed and loaded again, then it is as changed',
          () async {
        final Gatekeeper gate = await _load(store);
        await gate.setDefault(GateDefault.closed);
        await gate.close('chat', admit: bob);
        await gate.admit('sshnp', chuck);
        await gate.admitEverywhere(dave);

        final Gatekeeper again = await _load(GateStore(keyValueStore, alice));
        expect(again.defaultMode, GateDefault.closed);
        _expectSame(again.entryFor('chat'), gate.entryFor('chat'));
        _expectSame(again.entryFor('sshnp'), gate.entryFor('sshnp'));
        expect(again.admittedEverywhere, {dave});
        expect(again.checkKey('msg.chat', chuck), GateVerdict.notAccepted);
      });

      test(
          'when a namespace is changed in two letter cases and loaded again,'
          ' then it has one record', () async {
        final Gatekeeper gate = await _load(store);
        await gate.close('Chat', admit: bob);
        await gate.admit('CHAT', chuck);
        await store.putEntry('Sshnp', ClosedRule({dave}));
        final Gatekeeper again = await _load(store);
        expect(again.namespaces, ['chat', 'sshnp']);
        expect(again.entryFor('chat')!.admitted, {bob, chuck});
        await store.deleteEntry('SSHNP');
        expect((await store.load()).entries.keys, ['chat']);
      });

      test(
          'when admissions are recorded without a rule and then removed, then'
          ' they read back and then the record is gone', () async {
        final Gatekeeper gate = await _load(store);
        await gate.admit('chat', bob);
        GateRecords records = await store.load();
        expect(records.entries['chat'], isA<RecordedAdmissions>());
        expect(records.entries['chat']!.admitted, {bob});
        await gate.remove('chat', bob);
        records = await store.load();
        expect(records.entries, isEmpty);
        expect(
            await keyValueStore.exists('local:chat.rule.gate$alice'), isFalse);
      });

      test(
          'when rules are removed and the gate is loaded again, then no rule'
          ' comes back and only admissions are recorded', () async {
        final Gatekeeper gate = await _load(store);
        await gate.close('chat');
        await gate.close('photos', admit: bob);
        await gate.removeRule('chat');
        await gate.removeRule('photos');
        expect(
            await keyValueStore.exists('local:chat.rule.gate$alice'), isFalse);
        final Gatekeeper again = await _load(store);
        expect(again.namespaces, ['photos']);
        expect(again.entryFor('photos'), isA<RecordedAdmissions>());
        expect(again.check('chat', chuck), GateVerdict.admitted);
        expect(again.check('photos', chuck), GateVerdict.admitted);
      });

      for (final (
            String change,
            Future<void> Function(Gatekeeper) first,
            Future<void> Function(Gatekeeper) second,
            void Function(Gatekeeper) expectBoth
          ) in [
        (
          'the default is set',
          (gate) => gate.setDefault(GateDefault.closed),
          (gate) => gate.setDefault(GateDefault.ungated),
          (gate) => expect(gate.defaultMode, GateDefault.ungated)
        ),
        (
          'the namespace is closed again',
          (gate) => gate.admit('chat', dave),
          (gate) => gate.close('chat', admit: chuck),
          (gate) =>
              _expectSame(gate.entryFor('chat'), ClosedRule({bob, chuck, dave}))
        ),
        (
          'its rule is removed',
          (gate) => gate.admit('chat', dave),
          (gate) => gate.removeRule('chat'),
          (gate) => _expectSame(
              gate.entryFor('chat'), RecordedAdmissions({bob, dave}))
        ),
        (
          'another atSign is admitted',
          (gate) => gate.admit('chat', dave),
          (gate) => gate.admit('chat', chuck),
          (gate) =>
              _expectSame(gate.entryFor('chat'), ClosedRule({bob, chuck, dave}))
        ),
        (
          'an atSign is removed',
          (gate) => gate.admit('chat', dave),
          (gate) => gate.remove('chat', bob),
          (gate) => _expectSame(gate.entryFor('chat'), ClosedRule({dave}))
        ),
        (
          'another atSign is admitted atSign-wide',
          (gate) => gate.admitEverywhere(dave),
          (gate) => gate.admitEverywhere(chuck),
          (gate) => expect(gate.admittedEverywhere, {bob, chuck, dave})
        ),
        (
          'an atSign is removed atSign-wide',
          (gate) => gate.admitEverywhere(dave),
          (gate) => gate.removeEverywhere(bob),
          (gate) => expect(gate.admittedEverywhere, {dave})
        ),
      ]) {
        test(
            'when $change while an earlier change is being written, then it waits'
            ' and both take effect', () async {
          final Gatekeeper before = await _load(store);
          await before.close('chat', admit: bob);
          await before.admitEverywhere(bob);

          final _HeldStore held = _HeldStore(store);
          final Gatekeeper gate = await _load(held);
          final Future<void> firstDone = first(gate);
          final Future<void> secondDone = second(gate);
          await pumpEventQueue();
          expect(held.begun, 1,
              reason: 'the second change is read from what the first leaves, so'
                  ' it begins only when the first has taken effect');
          held.release();
          await Future.wait([firstDone, secondDone]);
          expect(held.begun, 2);
          expectBoth(gate);
          expectBoth(await _load(store));
        });
      }

      for (final MapEntry<String, Atsign> who in {
        'a 55-letter atSign': '@${'a' * 55}'.toAtsign(),
        'a 20-emoji atSign': '@${'\u{1F600}' * 20}'.toAtsign(),
        'the atSign longest in UTF-7': longestInUtf7,
        if (backend == AtPersistenceBackendId.sqlite)
          'a 55-emoji atSign': '@${'\u{1F600}' * 55}'.toAtsign(),
      }.entries) {
        test(
            'when ${who.key} sets a rule and admissions on the longest namespace,'
            ' then they read back; one character more is refused before any'
            ' write', () async {
          final GateStore whoseStore = GateStore(keyValueStore, who.value);
          final _CountingStore counting = _CountingStore(whoseStore);
          final Gatekeeper gate = await _load(counting);
          final int most = Gatekeeper.maxNamespaceLength;
          final String ruled = '${'r' * (most - 5)}.chat';
          final String recorded = 'n' * most;
          expect(ruled.length, most);

          await gate.close(ruled, admit: chuck);
          await gate.admit(recorded, bob);
          await gate.admitEverywhere(dave);
          await gate.setDefault(GateDefault.closed);
          final Gatekeeper again = await _load(whoseStore);
          expect(again.namespaces.toSet(), {ruled, recorded});
          _expectSame(again.entryFor(ruled), gate.entryFor(ruled));
          _expectSame(again.entryFor(recorded), gate.entryFor(recorded));
          expect(again.admittedEverywhere, {dave});
          expect(again.defaultMode, GateDefault.closed);

          final int before = counting.entriesPut;
          for (final Future<void> Function() change in [
            () => gate.close('r$ruled'),
            () => gate.admit('n$recorded', bob),
          ]) {
            await expectLater(
                change(),
                throwsA(isA<IllegalArgumentException>().having(
                    (e) => e.message,
                    'message',
                    'A namespace with a rule or recorded admissions may have at'
                        ' most $most characters')));
          }
          expect(counting.entriesPut, before);
          expect(gate.namespaces.toSet(), {ruled, recorded});
        });
      }

      test(
          'when it loads with no default recorded, then the starting default is'
          ' recorded and a later starting default changes nothing', () async {
        final Gatekeeper gate = await Gatekeeper.load(store,
            startingDefault: () async => GateDefault.closed);
        expect(gate.defaultMode, GateDefault.closed);
        expect((await store.load()).defaultMode, GateDefault.closed);

        final Gatekeeper again = await Gatekeeper.load(store,
            startingDefault: () =>
                fail('a starting default was asked for with one recorded'));
        expect(again.defaultMode, GateDefault.closed);
      });

      test(
          'when it loads with a default recorded, then the starting default is'
          ' not asked for', () async {
        await store.putDefault(GateDefault.ungated);
        final Gatekeeper gate = await Gatekeeper.load(store,
            startingDefault: () =>
                fail('a starting default was asked for with one recorded'));
        expect(gate.defaultMode, GateDefault.ungated);
      });

      test('when its records are written, then each holds these fields',
          () async {
        await store.putDefault(GateDefault.closed);
        await store.putEntry('chat', ClosedRule({bob}));
        await store.putEntry('sshnp', RecordedAdmissions({dave}));
        await store.putAdmittedEverywhere({bob, dave});
        for (final MapEntry<String, String> record in {
          'local:default.gate@alice': '{"default":"closed"}',
          'local:chat.rule.gate@alice': '{"mode":"closed","admitted":["@bob"]}',
          'local:sshnp.rule.gate@alice': '{"mode":"none","admitted":["@dave"]}',
          'local:admitted.gate@alice': '{"admitted":["@bob","@dave"]}',
        }.entries) {
          expect((await keyValueStore.get(record.key))!.data, record.value);
        }
      });

      test(
          'when its records hold fields this atServer does not know, then they'
          ' are ignored and the closed namespace stays closed', () async {
        for (final MapEntry<String, String> record in {
          'local:default.gate@alice': '{"default":"ungated","since":1}',
          'local:chat.rule.gate@alice':
              '{"mode":"closed","admitted":["@bob"],"denied":["@chuck"],'
                  '"settings":{"limit":3}}',
          'local:admitted.gate@alice': '{"admitted":["@dave"],"since":1}',
          'local:chat.quarantine.gate@alice': '{"quarantined":[]}',
        }.entries) {
          await keyValueStore.put(record.key, AtData()..data = record.value);
        }
        final Gatekeeper gate = await _load(store);
        expect(gate.namespaces, ['chat']);
        expect(gate.check('chat', bob), GateVerdict.admitted);
        expect(gate.check('chat', chuck), GateVerdict.notAccepted);
        expect(gate.check('chat', dave), GateVerdict.notAccepted);
      });

      for (final (String key, String? data, String problem) in [
        ('chat.rule', 'chuck {', 'is not a JSON object'),
        ('chat.rule', '["@chuck"]', 'is not a JSON object'),
        ('chat.rule', null, 'is not a JSON object'),
        (
          'chat.rule',
          '{"mode":"open","admitted":["@chuck"]}',
          'has an unknown mode'
        ),
        ('chat.rule', '{"admitted":["@chuck"]}', 'has an unknown mode'),
        for (final String admitted in [
          '{"mode":"closed"}',
          '{"mode":"closed","admitted":"@chuck"}',
          '{"mode":"closed","admitted":[7]}',
          '{"mode":"none","admitted":["@chuck@dave"]}',
        ])
          (
            'chat.rule',
            admitted,
            'has an admitted set that is not a list of atSigns'
          ),
        (
          '${'n' * (Gatekeeper.maxNamespaceLength + 1)}.rule',
          '{"mode":"closed","admitted":[]}',
          'names no namespace a rule may have'
        ),
        (
          'chat..rule',
          '{"mode":"closed","admitted":[]}',
          'names no namespace a rule may have'
        ),
        ('default', '{"default":"chuck"}', 'has an unknown default'),
        ('default', '{}', 'has an unknown default'),
        ('default', null, 'is not a JSON object'),
        ('admitted', 'chuck', 'is not a JSON object'),
        ('admitted', '{}', 'has an admitted set that is not a list of atSigns'),
        for (final String key in ['chat.rule', 'admitted', 'default'])
          for (final String json in ['null', '1', '"x"', '[]'])
            (key, json, 'is not a JSON object'),
      ]) {
        test(
            'when its $key record holds $data, then loading names the record and'
            ' what is wrong, and records nothing', () async {
          await store.putEntry('sshnp', ClosedRule(const []));
          final String recordKey = 'local:$key.gate@alice';
          await keyValueStore.put(recordKey, AtData()..data = data);
          await expectLater(
              _load(store),
              throwsA(isA<GateRecordException>()
                  .having((e) => e.key, 'key', recordKey)
                  .having((e) => e.problem, 'problem', problem)
                  .having((e) => '$e', 'message',
                      allOf(contains(recordKey), isNot(contains('chuck'))))));
          expect(await keyValueStore.exists('local:default.gate@alice'),
              key == 'default');
        });
      }

      test(
          'when it holds more than the caps now allow, then what it holds stays'
          ' and growth is refused', () async {
        await store.putEntry('chat', ClosedRule({bob, dave}));
        await store.putEntry('sshnp', ClosedRule(const []));
        final Gatekeeper gate = await _load(store,
            limits: const GateLimits(maxNamespaces: 1, maxAdmitted: 1));
        expect(gate.check('chat', bob), GateVerdict.admitted);
        expect(gate.check('chat', dave), GateVerdict.admitted);
        for (final Future<void> Function() change in [
          () => gate.admit('chat', chuck),
          () => gate.close('photos'),
        ]) {
          await expectLater(change(), throwsA(isA<IllegalArgumentException>()));
        }
      });
    });
  }

  group('Given the longest namespace a rule may have', () {
    setUp(() async => await verbTestsSetUp());
    tearDown(() async => await verbTestsTearDown());

    Future<void> put(String key) => keyValueStore.put(key, AtData()..data = '');

    test(
        'when Hive keeps a record with a 16-character suffix for the atSign'
        ' longest in UTF-7, then it just fits', () async {
      String key(int length) =>
          'local:${'n' * length}.quarantine.gate$longestInUtf7';
      await put(key(Gatekeeper.maxNamespaceLength));
      await expectLater(put(key(Gatekeeper.maxNamespaceLength + 1)),
          throwsA(isA<DataStoreException>()));
    });

    test(
        'when an atSign is one character longer in UTF-7, then Hive does not'
        ' take its server authentication signing key', () async {
      String key(Atsign atSign) =>
          '$atSign:${AtConstants.atSigningPrivateKey}$atSign';
      await put(key(longestInUtf7));
      await expectLater(put(key('@aa${'\u263A' * 41}'.toAtsign())),
          throwsA(isA<DataStoreException>()));
    });
  });

  group('Given a store that fails to write', () {
    test(
        'when the gate is changed, then the change is refused and the gate is'
        ' as it was', () async {
      final _FailingStore store = _FailingStore();
      final Gatekeeper gate = await _load(store);
      await expectLater(gate.setDefault(GateDefault.closed), throwsStateError);
      await expectLater(gate.close('chat', admit: bob), throwsStateError);
      await expectLater(gate.admitEverywhere(dave), throwsStateError);
      expect(gate.defaultMode, GateDefault.ungated);
      expect(gate.entryFor('chat'), isNull);
      expect(gate.admittedEverywhere, isEmpty);

      store.failing = false;
      await gate.close('chat');
      store.failing = true;
      await expectLater(gate.admit('chat', bob), throwsStateError);
      await expectLater(gate.removeRule('chat'), throwsStateError);
      expect(gate.entryFor('chat'), isA<ClosedRule>());
      expect(gate.entryFor('chat')!.admitted, isEmpty);

      store.failing = false;
      await gate.admit('photos', bob);
      store.failing = true;
      await expectLater(gate.remove('photos', bob), throwsStateError);
      expect(gate.entryFor('photos')!.admitted, {bob});
      await gate.remove('sshnp', bob);

      store.failing = false;
      await gate.admitEverywhere(dave);
      store.failing = true;
      await expectLater(gate.removeEverywhere(dave), throwsStateError);
      expect(gate.admittedEverywhere, {dave});
    });
  });
}

void _expectSame(GateEntry? actual, GateEntry? expected) {
  expect(actual.runtimeType, expected.runtimeType);
  expect(actual?.admitted, expected?.admitted);
}

/// The gate [store] holds, with the ungated default when none is recorded.
Future<Gatekeeper> _load(GateStore store,
        {GateLimits limits = const GateLimits()}) =>
    Gatekeeper.load(store,
        startingDefault: () async => GateDefault.ungated, limits: limits);

/// A store that counts the entries put in [_store].
class _CountingStore extends Fake implements GateStore {
  final GateStore _store;
  int entriesPut = 0;

  _CountingStore(this._store);

  @override
  Future<GateRecords> load() => _store.load();

  @override
  Future<void> putDefault(GateDefault mode) => _store.putDefault(mode);

  @override
  Future<void> putAdmittedEverywhere(Set<Atsign> atSigns) =>
      _store.putAdmittedEverywhere(atSigns);

  @override
  Future<void> putEntry(String namespace, GateEntry entry) {
    entriesPut++;
    return _store.putEntry(namespace, entry);
  }
}

/// A store that holds its first write to [_store] until [release] is called.
class _HeldStore extends Fake implements GateStore {
  final GateStore _store;
  final Completer<void> _released = Completer<void>();

  /// How many writes have begun.
  int begun = 0;

  _HeldStore(this._store);

  void release() => _released.complete();

  Future<void> _write(Future<void> Function() write) async {
    begun++;
    if (begun == 1) {
      await _released.future;
    }
    await write();
  }

  @override
  Future<GateRecords> load() => _store.load();

  @override
  Future<void> putDefault(GateDefault mode) =>
      _write(() => _store.putDefault(mode));

  @override
  Future<void> putEntry(String namespace, GateEntry entry) =>
      _write(() => _store.putEntry(namespace, entry));

  @override
  Future<void> deleteEntry(String namespace) =>
      _write(() => _store.deleteEntry(namespace));

  @override
  Future<void> putAdmittedEverywhere(Set<Atsign> atSigns) =>
      _write(() => _store.putAdmittedEverywhere(atSigns));
}

/// A store whose writes fail while [failing] is set.
class _FailingStore extends Fake implements GateStore {
  bool failing = true;

  Future<void> _write() async {
    if (failing) {
      throw StateError('the keystore refused the write');
    }
  }

  @override
  Future<GateRecords> load() async =>
      GateRecords(GateDefault.ungated, {}, {});

  @override
  Future<void> putDefault(GateDefault mode) => _write();

  @override
  Future<void> putEntry(String namespace, GateEntry entry) => _write();

  @override
  Future<void> deleteEntry(String namespace) => _write();

  @override
  Future<void> putAdmittedEverywhere(Set<Atsign> atSigns) => _write();
}
