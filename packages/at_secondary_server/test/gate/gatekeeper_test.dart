import 'dart:async';
import 'dart:math';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:logging/logging.dart';
import 'package:test/test.dart';

/// The gate's verdicts, and the changes that lead to them.
void main() {
  final Atsign bob = '@bob'.toAtsign();
  final Atsign chuck = '@chuck'.toAtsign();
  final Atsign dave = '@dave'.toAtsign();

  group('Given the ungated default and no rule', () {
    test('when an atSign reaches a namespace, then it is admitted', () {
      expect(Gatekeeper().checkKey('pic.photos', chuck), GateVerdict.admitted);
    });

    test('when an atSign sends a namespace-less key, then it is admitted', () {
      expect(Gatekeeper().checkKey('location', chuck), GateVerdict.admitted);
    });
  });

  group('Given the closed default and no rule', () {
    late Gatekeeper gate;
    setUp(() => gate = Gatekeeper(defaultMode: GateDefault.closed));

    test('when an atSign reaches a namespace, then it is not accepted', () {
      expect(gate.checkKey('pic.photos', chuck), GateVerdict.notAccepted);
    });

    test(
        'when an atSign admitted somewhere sends a namespace-less exchange on'
        ' the short list, then it is admitted', () async {
      await gate.close('chat', admit: dave);
      expect(gate.checkKey('shared_key', dave),
          GateVerdict.admitted);
    });

    test(
        'when an atSign admitted somewhere sends a namespace-less exchange off'
        ' the short list, then it is not accepted', () async {
      await gate.close('chat', admit: dave);
      expect(gate.checkKey('location', dave), GateVerdict.notAccepted);
    });

    test(
        'when an atSign admitted only atSign-wide sends a namespace-less'
        ' exchange on the short list, then it is admitted', () async {
      await gate.admitEverywhere(dave);
      expect(gate.checkKey('shared_key', dave),
          GateVerdict.admitted);
    });
  });

  group('Given a closed namespace admitting only @bob', () {
    late Gatekeeper gate;
    setUp(() async {
      gate = Gatekeeper();
      await gate.close('chat', admit: bob);
    });

    test('when @bob reaches it, then it is admitted', () {
      expect(gate.checkKey('msg.chat', bob), GateVerdict.admitted);
    });

    test('when another atSign reaches it, then it is not accepted', () {
      expect(gate.checkKey('msg.chat', chuck), GateVerdict.notAccepted);
    });

    test(
        'when an atSign admitted atSign-wide reaches it, then it is not'
        ' accepted', () async {
      await gate.admitEverywhere(dave);
      expect(gate.checkKey('msg.chat', dave), GateVerdict.notAccepted);
    });

    test('when a key beneath it is reached, then its rule decides', () {
      expect(gate.checkKey('msg.group.chat', chuck), GateVerdict.notAccepted);
    });

    test('when a more specific rule covers the key, then that rule decides',
        () async {
      await gate.close('invitations.chat', admit: chuck);
      expect(
          gate.checkKey('inv1.invitations.chat', chuck), GateVerdict.admitted);
      expect(
          gate.checkKey('inv1.invitations.chat', bob), GateVerdict.notAccepted);
    });

    test(
        'when it is set closed again, then its admitted set stays and @dave'
        ' is admitted too', () async {
      await gate.close('chat', admit: dave);
      expect(gate.checkKey('msg.chat', bob), GateVerdict.admitted);
      expect(gate.checkKey('msg.chat', dave), GateVerdict.admitted);
    });

    test(
        'when an atSign admitted in another namespace reaches it, then it is'
        ' not accepted', () async {
      await gate.close('photos', admit: dave);
      expect(gate.checkKey('msg.chat', dave), GateVerdict.notAccepted);
    });

    test('when two atSigns are admitted at once, then both are admitted',
        () async {
      await Future.wait([gate.admit('chat', chuck), gate.admit('chat', dave)]);
      expect(gate.entryFor('chat')!.admitted, {bob, chuck, dave});
    });
  });

  group('Given a namespace with no rule', () {
    late Gatekeeper gate;
    setUp(() => gate = Gatekeeper());

    test(
        'when an atSign is admitted in it, then the admission is recorded'
        ' without a rule', () async {
      await gate.admit('chat', bob);
      expect(gate.entryFor('chat'), isA<RecordedAdmissions>());
      expect(gate.entryFor('chat')!.admitted, {bob});
      expect(gate.namespaces, ['chat']);
    });

    test('when an atSign is removed from it, then nothing is recorded',
        () async {
      await gate.remove('chat', bob);
      expect(gate.entryFor('chat'), isNull);
    });

    test(
        'when the last admission recorded in it is removed, then the namespace'
        ' is forgotten', () async {
      await gate.admit('chat', bob);
      await gate.admit('chat', dave);
      await gate.remove('chat', bob);
      expect(gate.entryFor('chat')!.admitted, {dave});
      await gate.remove('chat', dave);
      expect(gate.entryFor('chat'), isNull);
      expect(gate.namespaces, isEmpty);
    });

    test('when a rule is set on it, then the rule starts from its admissions',
        () async {
      await gate.admit('chat', bob);
      await gate.close('chat');
      expect(gate.entryFor('chat'), isA<ClosedRule>());
      expect(gate.entryFor('chat')!.admitted, {bob});
    });
  });

  group('Given admissions recorded without a rule, under the closed default',
      () {
    late Gatekeeper gate;
    setUp(() async {
      gate = Gatekeeper(defaultMode: GateDefault.closed);
      await gate.admit('chat', bob);
    });

    test('when an atSign recorded there reaches it, then it is admitted', () {
      expect(gate.checkKey('msg.chat', bob), GateVerdict.admitted);
    });

    test('when another atSign reaches it, then it is not accepted', () {
      expect(gate.checkKey('msg.chat', chuck), GateVerdict.notAccepted);
    });

    test(
        'when a namespace beneath it with no rule is reached, then its'
        ' admissions decide', () {
      expect(gate.checkKey('msg.group.chat', bob), GateVerdict.admitted);
      expect(gate.checkKey('msg.group.chat', chuck), GateVerdict.notAccepted);
    });

    test(
        'when a more specific namespace has admissions recorded too, then'
        ' both count', () async {
      await gate.admit('invitations.chat', dave);
      expect(
          gate.checkKey('inv1.invitations.chat', dave), GateVerdict.admitted);
      expect(gate.checkKey('inv1.invitations.chat', bob), GateVerdict.admitted);
      expect(gate.checkKey('msg.chat', dave), GateVerdict.notAccepted);
    });

    test(
        'when a rule is set beneath it, then the rule starts from its own'
        ' namespace and refuses @bob', () async {
      await gate.close('invitations.chat');
      expect(
          gate.checkKey('inv1.invitations.chat', bob), GateVerdict.notAccepted);
      expect(gate.checkKey('msg.chat', bob), GateVerdict.admitted);
    });

    test(
        'when an atSign admitted atSign-wide reaches it, or a namespace with'
        ' nothing recorded, then it is admitted', () async {
      await gate.admitEverywhere(dave);
      expect(gate.checkKey('msg.chat', dave), GateVerdict.admitted);
      expect(gate.checkKey('pic.photos', dave), GateVerdict.admitted);
      expect(gate.checkKey('pic.photos', chuck), GateVerdict.notAccepted);
    });

    test('when a rule covers a namespace beneath it, then the rule decides',
        () async {
      await gate.close('invitations.chat', admit: chuck);
      expect(
          gate.checkKey('inv1.invitations.chat', chuck), GateVerdict.admitted);
      expect(
          gate.checkKey('inv1.invitations.chat', bob), GateVerdict.notAccepted);
    });

    test(
        'when an atSign recorded there sends a namespace-less exchange on the'
        ' short list, then it is admitted', () {
      expect(gate.checkKey('shared_key', bob),
          GateVerdict.admitted);
    });

    test(
        'when an atSign recorded only beneath a rule sends a namespace-less'
        ' exchange on the short list, then it is not accepted', () async {
      await gate.close('sshnp');
      await gate.admit('device.sshnp', dave);
      expect(gate.checkKey('shared_key', dave),
          GateVerdict.notAccepted);
    });
  });

  group('Given admissions recorded beneath a closed rule', () {
    for (final GateDefault defaultMode in GateDefault.values) {
      test(
          'when the default is ${defaultMode.name} and an atSign recorded'
          ' beneath reaches it, then the rule decides', () async {
        final Gatekeeper gate = Gatekeeper(defaultMode: defaultMode);
        await gate.close('chat', admit: bob);
        await gate.admit('invitations.chat', dave);
        expect(gate.checkKey('inv1.invitations.chat', dave),
            GateVerdict.notAccepted);
        expect(gate.checkKey('inv1.invitations.chat', chuck),
            GateVerdict.notAccepted);
        expect(
            gate.checkKey('inv1.invitations.chat', bob), GateVerdict.admitted);
      });
    }
  });

  group('Given a rule to remove', () {
    late Gatekeeper gate;
    setUp(() async {
      gate = Gatekeeper(defaultMode: GateDefault.closed);
      await gate.close('chat', admit: bob);
    });

    test(
        'when it is removed, then its admitted set stays recorded, without a'
        ' rule', () async {
      await gate.removeRule('chat');
      final GateEntry entry = gate.entryFor('chat')!;
      expect(entry, isA<RecordedAdmissions>());
      expect(entry.admitted, {bob});
      expect(gate.checkKey('msg.chat', bob), GateVerdict.admitted);
      expect(gate.checkKey('msg.chat', chuck), GateVerdict.notAccepted);
    });

    test('when a rule admitting nobody is removed, then nothing is recorded',
        () async {
      await gate.close('photos');
      await gate.removeRule('photos');
      expect(gate.entryFor('photos'), isNull);
      expect(gate.namespaces, ['chat']);
    });

    test(
        'when a namespace with no rule has its rule removed, then it is as'
        ' it was', () async {
      await gate.admit('sshnp', bob);
      await gate.removeRule('sshnp');
      await gate.removeRule('photos');
      expect(gate.entryFor('sshnp')!.admitted, {bob});
      expect(gate.entryFor('photos'), isNull);
    });
  });

  group('Given a gate to check', () {
    test(
        'when an atSign admitted atSign-wide is checked, then it is admitted'
        ' where no rule covers and not accepted where one does', () async {
      final Gatekeeper gate = Gatekeeper(defaultMode: GateDefault.closed);
      await gate.admitEverywhere(bob);
      expect(gate.check('sshnp', bob), GateVerdict.admitted);
      expect(gate.check('sshnp', chuck), GateVerdict.notAccepted);
      await gate.close('sshnp');
      expect(gate.check('sshnp', bob), GateVerdict.notAccepted);
    });
  });

  group('Given a key whose namespace is longer than a rule may be set on', () {
    final String longest = 'n' * Gatekeeper.maxNamespaceLength;

    test('when a rule covers it, then the rule decides', () async {
      final Gatekeeper gate = Gatekeeper();
      await gate.close('chat', admit: bob);
      await gate.close(longest, admit: chuck);
      for (final (String namespace, Atsign admitted, Atsign other) in [
        ('${'a.' * 1000}chat', bob, chuck),
        ('${'a' * 1000}.chat', bob, chuck),
        ('a.$longest', chuck, bob),
        ('${'a.' * 1000}$longest', chuck, bob),
      ]) {
        expect(gate.check(namespace, admitted), GateVerdict.admitted);
        expect(gate.check(namespace, other), GateVerdict.notAccepted);
      }
    });

    test('when no rule covers it, then the default decides', () async {
      final Gatekeeper gate = Gatekeeper(defaultMode: GateDefault.closed);
      await gate.admit('chat', bob);
      await gate.close(longest, admit: chuck);
      expect(gate.check('${'a.' * 1000}chat', bob), GateVerdict.admitted);
      expect(gate.check('${'a.' * 1000}chat', chuck), GateVerdict.notAccepted);
      expect(gate.check('a$longest', chuck), GateVerdict.notAccepted);
      expect(gate.check('${'a.' * 1000}photos', bob), GateVerdict.notAccepted);
    });

    test('when it has 100,000 labels, then it is decided within a second', () {
      final Gatekeeper gate = Gatekeeper(defaultMode: GateDefault.closed);
      final String namespace = '${'a.' * 99999}chat';
      final Stopwatch elapsed = Stopwatch()..start();
      expect(gate.check(namespace, bob), GateVerdict.notAccepted);
      expect(gate.governedBy(namespace), isNull);
      expect(elapsed.elapsed, lessThan(const Duration(seconds: 1)),
          reason: 'a decision looks up only the suffixes short enough to have'
              ' a rule');
    });
  });

  group('Given a namespace spelt in another letter case', () {
    final Atsign eclair = '@\u00c9clair'.toAtsign();

    test('when a rule is set on it twice, then there is one rule', () async {
      final Gatekeeper gate = Gatekeeper();
      await gate.close('Chat', admit: bob);
      await gate.close('chat', admit: eclair);
      expect(gate.namespaces, ['chat']);
      expect(gate.entryFor('CHAT')!.admitted, {bob, eclair});
    });

    test('when a key beneath a rule is reached, then the rule decides',
        () async {
      final Gatekeeper gate = Gatekeeper();
      await gate.close('chat', admit: '@\u00e9CLAIR'.toAtsign());
      for (final String key in [
        'msg.chat',
        'msg.CHAT',
        'Msg.Group.Chat',
        'msg.CHAT@alice',
        'public:msg.CHAT@alice',
        '@bob:msg.CHAT@alice',
        'cached:@b.ob:msg.CHAT@al.ice',
        'cached:@bob:msg.CHAT',
        'msg.ch at',
        'msg.ch${' ' * 200}at',
        'msg.chat${' ' * 200}@alice',
      ]) {
        expect(gate.checkKey(key, eclair), GateVerdict.admitted, reason: key);
        expect(gate.checkKey(key, bob), GateVerdict.notAccepted, reason: key);
      }
      expect(gate.check('CHAT', eclair), GateVerdict.admitted);
      expect(gate.check('CHAT', bob), GateVerdict.notAccepted);
    });

    test(
        'when a key beneath admissions recorded without a rule is reached, then'
        ' they decide', () async {
      final Gatekeeper gate = Gatekeeper(defaultMode: GateDefault.closed);
      await gate.admit('Chat', eclair);
      expect(gate.checkKey('msg.cHAT@alice', eclair), GateVerdict.admitted);
      expect(gate.checkKey('msg.cHAT@alice', bob), GateVerdict.notAccepted);
    });

    test(
        'when it is changed or read, then the one namespace is changed or'
        ' read', () async {
      final Gatekeeper gate = Gatekeeper();
      await gate.close('chat', admit: bob);
      await gate.admit('CHAT', eclair);
      await gate.remove('cHat', bob);
      expect(gate.entryFor('Chat')!.admitted, {eclair});
      expect(gate.governedBy('Group.Chat'), 'chat');
      await gate.removeRule('CHat');
      expect(gate.entryFor('chat'), isA<RecordedAdmissions>());
      await gate.remove('CHAT', eclair);
      expect(gate.namespaces, isEmpty);
    });
  });

  group('Given a key with no namespace', () {
    for (final String key in [
      'location@al.ice',
      'public:location@al.ice',
      '@b.ob:location@al.ice',
      'cached:@b.ob:location@al.ice',
    ]) {
      test(
          'when $key is reached, then a dot in an atSign is not taken for a'
          ' namespace', () async {
        final Gatekeeper gate = Gatekeeper();
        await gate.close('ice');
        expect(gate.checkKey(key, bob), GateVerdict.admitted);
        await gate.setDefault(GateDefault.closed);
        await gate.admit('chat', bob);
        expect(gate.checkKey(key, bob), GateVerdict.notAccepted);
      });
    }
  });

  group('Given text that is not a namespace', () {
    for (final String text in [
      '',
      '.chat',
      'a..b',
      'chat.',
      'a b',
      ' chat',
      'a:b',
      'chat@alice',
      '*',
      '*.chat',
      'caf\u00e9',
      '\u212achat',
    ]) {
      test('when "$text" is changed, then it is refused and nothing changes',
          () async {
        final Gatekeeper gate = Gatekeeper();
        for (final Future<void> Function() change in [
          () => gate.close(text),
          () => gate.removeRule(text),
          () => gate.admit(text, bob),
          () => gate.remove(text, bob),
        ]) {
          await expectLater(change(), throwsA(isA<InvalidSyntaxException>()));
        }
        expect(gate.namespaces, isEmpty);
      });
    }
  });

  group('Given many gates with rules and admissions chosen at random', () {
    test(
        'when keys are reached, in any letter case and with any scope and owner,'
        ' then each verdict is the one the rules give read one by one',
        () async {
      for (int seed = 0; seed < 400; seed++) {
        final Random random = Random(seed);
        T any<T>(List<T> from) => from[random.nextInt(from.length)];
        String inAnyCase(String text) =>
            String.fromCharCodes(text.codeUnits.map((unit) => random.nextBool()
                ? String.fromCharCode(unit).toUpperCase().codeUnitAt(0)
                : unit));
        String namespace(int most) => [
              for (int i = random.nextInt(most); i >= 0; i--)
                any(['chat', 'mychat', 'a', 'b', 'chat-x', 'rule', 'n' * 50])
            ].join('.');
        String atSign() => any(['@bob', '@d.ave', '@caf\u00e9', '@\u{1F600}']);

        final _RulesReadOneByOne expected =
            _RulesReadOneByOne(closedDefault: random.nextBool());
        final Gatekeeper gate = Gatekeeper(
            defaultMode: expected.closedDefault
                ? GateDefault.closed
                : GateDefault.ungated);
        for (int i = random.nextInt(10); i > 0; i--) {
          final String where = namespace(2);
          final Atsign who = inAnyCase(atSign()).toAtsign();
          switch (random.nextInt(5)) {
            case 0 || 1:
              await gate.close(inAnyCase(where), admit: who);
              expected.closed.add(where);
              expected.admitted.add((where, who));
            case 2:
              await gate.admit(inAnyCase(where), who);
              expected.admitted.add((where, who));
            case 3:
              await gate.removeRule(inAnyCase(where));
              expected.closed.remove(where);
            case 4:
              await gate.remove(inAnyCase(where), who);
              expected.admitted.remove((where, who));
          }
        }
        for (int i = 0; i < 20; i++) {
          final String name = any([
            'k', 'shared_key', 'k.${namespace(4)}', 'k..${namespace(2)}', //
            'k.chat.',
          ]);
          final String scope = any(['', 'public:', '@b.ob:', 'cached:@bob:']);
          final String key =
              '$scope${inAnyCase(name)}${any(['', '@al.ice'])}';
          final Atsign who = inAnyCase(atSign()).toAtsign();
          expect(
              gate.checkKey(key, who),
              expected.admits(name, who,
                      onShortList: name == 'shared_key' &&
                          const ['', '@b.ob:'].contains(scope))
                  ? GateVerdict.admitted
                  : GateVerdict.notAccepted,
              reason: 'seed $seed: $who reaches $key');
        }
      }
    });
  });

  group('Given the atSign-wide set', () {
    test(
        'when an atSign is admitted and then removed, then it is admitted'
        ' nowhere', () async {
      final Gatekeeper gate = Gatekeeper();
      await gate.admitEverywhere(bob);
      await gate.removeEverywhere(bob);
      expect(gate.admittedEverywhere, isEmpty);
    });
  });

  group("Given the operator's caps", () {
    test(
        'when an atSign at its cap of namespaces with a rule or recorded'
        ' admissions adds another, then it is refused and nothing changes',
        () async {
      final Gatekeeper gate =
          Gatekeeper(limits: const GateLimits(maxNamespaces: 2));
      await gate.close('a.chat');
      await gate.admit('b.chat', bob);
      await expectLater(
          gate.admit('c.chat', bob), throwsA(isA<IllegalArgumentException>()));
      await expectLater(
          gate.close('c.chat'), throwsA(isA<IllegalArgumentException>()));
      expect(gate.namespaces, ['a.chat', 'b.chat']);
      await gate.close('b.chat');
      await gate.admit('a.chat', dave);
      expect(gate.entryFor('b.chat')!.admitted, {bob});
    });

    test(
        'when a full set is added to, then it is refused and nothing changes;'
        ' re-adding a member succeeds', () async {
      final Gatekeeper gate = Gatekeeper(
          limits: const GateLimits(maxAdmitted: 1, maxAdmittedEverywhere: 1));
      await gate.admit('chat', bob);
      await gate.admitEverywhere(bob);
      for (final Future<void> Function() change in [
        () => gate.admit('chat', dave),
        () => gate.close('chat', admit: dave),
        () => gate.admitEverywhere(dave),
      ]) {
        await expectLater(change(), throwsA(isA<IllegalArgumentException>()));
      }
      expect(gate.entryFor('chat')!.admitted, {bob});
      expect(gate.entryFor('chat'), isA<RecordedAdmissions>());
      expect(gate.admittedEverywhere, {bob});
      await gate.admit('chat', bob);
      await gate.admitEverywhere(bob);
    });
  });

  group('Given a gate to read', () {
    test(
        'when a namespace a broader rule decides is read, then it names that'
        ' namespace', () async {
      final Gatekeeper gate = Gatekeeper(defaultMode: GateDefault.closed);
      await gate.close('chat');
      expect(gate.governedBy('invitations.chat'), 'chat');
      await gate.admit('invitations.chat', dave);
      expect(gate.governedBy('invitations.chat'), 'chat');
      expect(gate.governedBy('chat'), isNull);
      expect(gate.governedBy('photos'), isNull);
      await gate.close('invitations.chat');
      expect(gate.governedBy('invitations.chat'), isNull);
    });

    test(
        'when what was read is modified, then it is refused and the gate is as'
        ' it was', () async {
      final Gatekeeper gate = Gatekeeper();
      await gate.close('chat');
      await gate.admit('photos', bob);
      await gate.admitEverywhere(bob);
      for (final Set<Atsign> read in [
        gate.entryFor('chat')!.admitted,
        gate.entryFor('photos')!.admitted,
        gate.admittedEverywhere,
      ]) {
        expect(() => read.add(chuck), throwsUnsupportedError);
        expect(read.clear, throwsUnsupportedError);
      }
      gate.namespaces.clear();
      expect(gate.namespaces, ['chat', 'photos']);
      expect(gate.check('chat', chuck), GateVerdict.notAccepted);
    });

    test('when it is changed after it was read, then what was read stays',
        () async {
      final Gatekeeper gate = Gatekeeper();
      await gate.close('chat', admit: bob);
      await gate.admitEverywhere(bob);
      final GateEntry entry = gate.entryFor('chat')!;
      final Set<Atsign> everywhere = gate.admittedEverywhere;
      await gate.admit('chat', dave);
      await gate.admitEverywhere(dave);
      expect(entry.admitted, {bob});
      expect(everywhere, {bob});
    });

    test(
        'when an entry is made from a set, then a change to the set does not'
        ' reach it', () {
      final Set<Atsign> atSigns = {bob};
      final ClosedRule rule = ClosedRule(atSigns);
      atSigns.add(chuck);
      expect(rule.admitted, {bob});
    });
  });

  group('Given exchanges with other atSigns', () {
    test(
        'when an atSign is admitted somewhere, then it is admitted to an'
        ' exchange about the shared key and no other with no namespace',
        () async {
      final Gatekeeper gate = Gatekeeper(defaultMode: GateDefault.closed);
      await gate.close('chat', admit: bob);
      for (final (String key, bool admitted) in [
        ('shared_key', true),
        ('shared_key@al.ice', true),
        ('@b.ob:shared_key', true),
        ('@b.ob:shared_key@al.ice', true),
        ('@bob:Shared_KEY@alice', true),
        ('public:shared_key@alice', false),
        ('cached:@alice:shared_key@bob', false),
        ('shared_key_2@alice', false),
        ('location@alice', false),
        ('', false),
      ]) {
        expect(gate.admits(key, bob), admitted, reason: key);
        expect(gate.admits(key, chuck), isFalse, reason: key);
      }
    });

    test(
        'when one is required to be accepted, then it goes ahead only for an'
        ' atSign admitted there', () async {
      final Gatekeeper gate = Gatekeeper();
      await gate.close('chat', admit: bob);
      gate.requireAccepted('@alice:msg.chat@bob', bob);
      expect(() => gate.requireAccepted('@alice:msg.chat@chuck', chuck),
          throwsA(isA<NotAcceptedException>()));
    });

    test(
        'when one is refused, then the log names the atSign and the key on one'
        ' line, at info', () async {
      final Gatekeeper gate = Gatekeeper();
      await gate.close('chat', admit: bob);
      final Logger logger = Gatekeeper.logger.logger;
      final Level prior = logger.level;
      final List<LogRecord> logged = [];
      logger.level = Level.INFO;
      final StreamSubscription<LogRecord> logs =
          logger.onRecord.listen(logged.add);
      addTearDown(() async {
        logger.level = prior;
        await logs.cancel();
      });
      gate.requireAccepted('msg.chat@alice', bob);
      expect(() => gate.requireAccepted('a\nb.chat@alice', chuck),
          throwsA(isA<NotAcceptedException>()));
      expect(logged.single.level, Level.INFO);
      expect(logged.single.message,
          r'Not accepting an exchange from @chuck about a\nb.chat@alice');
    });
  });

  group("Given this atSign's own exchanges", () {
    test(
        'when an atSign is admitted in one namespace, then it is reached there'
        ' and about the shared key', () async {
      final Gatekeeper gate = Gatekeeper(defaultMode: GateDefault.closed);
      await gate.close('chat', admit: bob);
      for (final (String key, bool reached) in [
        ('@bob:status.chat@alice', true),
        ('@bob:shared_key@alice', true),
        ('@bob:location@alice', false),
        ('@bob:pic.photos@alice', false),
      ]) {
        expect(() => gate.requireReaches(key, bob),
            reached ? returnsNormally : throwsA(isA<NotAcceptedException>()),
            reason: key);
        expect(() => gate.requireReaches(key, chuck),
            throwsA(isA<NotAcceptedException>()),
            reason: key);
      }
      expect(gate.reachesAnywhere(bob), isTrue);
      expect(gate.reachesAnywhere(chuck), isFalse);
    });

    test(
        'when the closed default lets an atSign in, then it is reached'
        ' somewhere, unless a rule covers all that is recorded for it',
        () async {
      final Gatekeeper gate = Gatekeeper(defaultMode: GateDefault.closed);
      await gate.close('chat');
      await gate.admit('invitations.chat', bob);
      expect(gate.reachesAnywhere(bob), isFalse);
      await gate.admit('photos', bob);
      await gate.admitEverywhere(dave);
      expect(gate.reachesAnywhere(bob), isTrue);
      expect(gate.reachesAnywhere(dave), isTrue);
    });

    test(
        'when the gate has the ungated default and no rule, then it refuses'
        ' nothing, until it has either', () async {
      final Gatekeeper gate = Gatekeeper();
      await gate.admit('chat', bob);
      expect(gate.refusesNothing, isTrue);
      await gate.close('chat');
      expect(gate.refusesNothing, isFalse);
      expect(gate.reachesAnywhere(chuck), isTrue);
      expect(
          Gatekeeper(defaultMode: GateDefault.closed).refusesNothing, isFalse);
    });
  });

  group('Given work to run when an admission may have ended', () {
    late Gatekeeper gate;
    late int runs;
    setUp(() {
      gate = Gatekeeper();
      runs = 0;
      gate.onAdmissionLost = () async => runs++;
    });

    test(
        'when the gate is changed, then it runs unless the change only admits'
        ' or leaves nothing refused', () async {
      for (final (String what, Future<void> Function() change, bool ends) in [
        ('a recorded admission', () => gate.admit('photos', bob), false),
        ('an atSign-wide one', () => gate.admitEverywhere(bob), false),
        ('a rule', () => gate.close('chat'), true),
        ('a rule that admits', () => gate.close('chat', admit: bob), true),
        ('an admission', () => gate.admit('chat', dave), false),
        ('a removal', () => gate.remove('chat', dave), true),
        ('an atSign-wide removal', () => gate.removeEverywhere(bob), true),
        ('the default', () => gate.setDefault(GateDefault.closed), true),
        ('the rule removed', () => gate.removeRule('chat'), true),
        (
          'the default that refuses nothing',
          () => gate.setDefault(GateDefault.ungated),
          false
        ),
      ]) {
        runs = 0;
        await change();
        expect(runs, ends ? 1 : 0, reason: what);
      }
    });

    test(
        'when an atSign is removed, then the removal is in effect as it runs,'
        ' and completes after it', () async {
      await gate.close('chat', admit: bob);
      final List<String> order = [];
      gate.onAdmissionLost = () async {
        order.add('${gate.admits('msg.chat', bob)}');
        await Future<void>.delayed(Duration.zero);
        order.add('run');
      };
      await gate.remove('chat', bob);
      order.add('completed');
      expect(order, ['false', 'run', 'completed']);
    });
  });

  group('Given each kind of refused change', () {
    // NOTE a client tells these refusals, which share one error code, apart by
    // their messages.
    Future<String> refusal(Future<void> Function() change) async {
      try {
        await change();
      } on IllegalArgumentException catch (e) {
        return e.message;
      }
      fail('the change was not refused');
    }

    test('when it is refused, then its message is the one pinned for it',
        () async {
      final Gatekeeper gate = Gatekeeper(
          limits: const GateLimits(
              maxNamespaces: 2, maxAdmitted: 1, maxAdmittedEverywhere: 1));
      await gate.close('chat', admit: bob);
      await gate.admitEverywhere(bob);
      await gate.close('sshnp');
      expect(
          await refusal(() => gate.admit('photos', dave)),
          'This atSign already has 2 namespaces with a rule or recorded'
          ' admissions, the most it may have');
      for (final Future<void> Function(String) change in [
        (namespace) => gate.close(namespace),
        (namespace) => gate.admit(namespace, dave),
      ]) {
        expect(
            await refusal(
                () => change('n' * (Gatekeeper.maxNamespaceLength + 1))),
            'A namespace with a rule or recorded admissions may have at most'
            ' 112 characters');
      }
      expect(await refusal(() => gate.admit('chat', dave)),
          'chat already admits 1 atSigns, the most it may');
      expect(
          await refusal(() => gate.admitEverywhere(dave)),
          'The atSign-wide admitted set already holds 1 atSigns, the most it'
          ' may');
    });
  });
}

/// The verdicts of closed rules and recorded admissions, each namespace read in
/// turn.
class _RulesReadOneByOne {
  final bool closedDefault;
  final Set<String> closed = {};
  final Set<(String, Atsign)> admitted = {};

  _RulesReadOneByOne({required this.closedDefault});

  bool admits(String name, Atsign who, {required bool onShortList}) {
    if (!name.contains('.')) {
      return !closedDefault ||
          onShortList &&
              admitted.any((a) =>
                  a.$2 == who &&
                  (closed.contains(a.$1) || _closedOver('.${a.$1}').isEmpty));
    }
    final List<String> rules = _closedOver(name);
    if (rules.isNotEmpty) {
      return admitted.contains((rules.first, who));
    }
    return !closedDefault ||
        admitted.any((a) => a.$2 == who && name.endsWith('.${a.$1}'));
  }

  /// The closed namespaces [name] ends with, the longest first.
  List<String> _closedOver(String name) =>
      closed.where((n) => name.endsWith('.$n')).toList()
        ..sort((a, b) => b.length - a.length);
}
