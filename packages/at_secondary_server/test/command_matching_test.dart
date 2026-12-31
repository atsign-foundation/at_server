import 'dart:async';
import 'dart:convert';

import 'package:at_commons/at_commons.dart';
import 'package:at_lookup/at_lookup.dart' as at_lookup;
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:at_secondary/src/utils/secondary_util.dart';
import 'package:at_secondary/src/verb/executor/default_verb_executor.dart';
import 'package:at_secondary/src/verb/handler/otp_verb_handler.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import 'atsign_bound_harness.dart';
import 'test_utils.dart';

/// Catalogue: features/connection/command_matching.feature
void main() {
  setUpAll(() async => await verbTestsSetUpAll());

  group('A line terminator inside a command is a syntax error:', () {
    for (final String terminator in ['\n', '\r', '\u2028', '\u2029']) {
      final String name = 'U+${terminator.codeUnitAt(0).toRadixString(16)}';
      test(
          '$name, wherever it is, but in the key of a notify:, which the '
          'handler judges', () {
        final Matcher refused = throwsA(isA<InvalidSyntaxException>());
        const String notify = 'notify:@bob:phone.wavi@alice:hello';
        final int key = notify.indexOf('phone');
        final int owner = notify.indexOf('@alice');
        for (final String command in [
          notify,
          'llookup:phone.wavi@alice',
          'pkam:c2lnbmF0dXJl',
          'update:phone.wavi@alice hello',
          'update:json:{"atKey":"phone.wavi"}',
          'batch:[{"id":1}]',
          'enroll:request:{"appName":"wavi"}',
          'from:@alice:clientConfig:{"version":"3.0.0"}',
        ]) {
          expect(() => getVerbParam(command), returnsNormally);
          for (int at = 0; at <= command.length; at++) {
            final String holding = '${command.substring(0, at)}$terminator'
                '${command.substring(at)}';
            if (command == notify && at >= key && at <= owner) {
              expect(getVerbParam(holding)['atKey'], contains(terminator));
            } else {
              expect(() => getVerbParam(holding), refused,
                  reason: '$command at $at');
            }
          }
        }
        expect(
            () => getVerbParam('update:phone.wavi@alice '
                '${'v' * 300000}${terminator}v'),
            refused);
      });
    }
  });

  for (final AtPersistenceBackendId backend in AtPersistenceBackendId.values) {
    group('${backend.name}:', () {
      late Connection client;

      setUp(() async {
        await setUpAtSignBound(backend: backend);
        // NOTE delivery to @bob waits, so what is queued for it stays queued.
        when(() => mockSecondaryAddressFinder.findSecondary(bob))
            .thenAnswer((_) => Completer<at_lookup.SecondaryAddress>().future);
        client = aliceClient();
      });

      tearDown(() async => await verbTestsTearDown());

      /// What the atServer answers @alice's client's [command] with.
      Future<String> answer(String command) async {
        client.writes.clear();
        await send(command, client);
        return client.writes.single;
      }

      /// Expects [command] to be a syntax error that changes nothing.
      Future<void> expectRefused(String command) async {
        final List<Object?> before = await footprint();
        expect(await answer(command), startsWith('error:AT0003-'));
        expect(await footprint(), before);
        expectNothingLookedUp();
        expect(client.closeCount, 0);
      }

      group('A long value is read whole:', () {
        /// [length] characters, none like the one before it.
        String value(int length) => String.fromCharCodes(
            Iterable.generate(length, (i) => 0x61 + i % 26));

        for (final int size in [262145, 10230000]) {
          test('update: for phone.wavi@alice, $size', () async {
            final String given = value(size);

            expect(await answer('update:phone.wavi@alice $given'),
                startsWith('data:'));

            final String? stored =
                (await keyValueStore.get('phone.wavi@alice'))!.data;
            expect(stored == given, isTrue);
          });
        }

        test('update:json: for phone.wavi@alice, 5,000,000', () async {
          final String given = value(5000000);

          expect(
              await answer('update:json:${jsonEncode({
                    'atKey': 'phone.wavi',
                    'sharedBy': '@alice',
                    'value': given,
                    'metadata': {
                      'isPublic': false,
                      'isBinary': false,
                      'isEncrypted': false,
                    },
                  })}'),
              startsWith('data:'));

          final String? stored =
              (await keyValueStore.get('phone.wavi@alice'))!.data;
          expect(stored == given, isTrue);
        });

        test('notify: for @bob:phone.wavi@alice, 5,000,000', () async {
          final String given = value(5000000);

          expect(await answer('notify:@bob:phone.wavi@alice:$given'),
              startsWith('data:'));

          final AtNotification sent = (await notifStore.iterate().toList())
              .singleWhere((n) => n.type == NotificationType.sent);
          expect(sent.atValue == given, isTrue);
        });
      });

      group('The most characters before a value, or with none, is 262,144:',
          () {
        const String tooLong = 'error:AT0003-Invalid syntax : a command has at'
            ' most 262144 characters before its value\n@alice@';

        /// [before] and [after] with enough letters between them to make
        /// [length] characters.
        String filled(String before, String after, int length) =>
            '$before${'k' * (length - before.length - after.length)}$after';

        test('a command that carries no value', () async {
          expect(await answer(filled('notify:status:', '', 262144)),
              'data:null\n@alice@');
          expect(await answer(filled('notify:status:', '', 262145)), tooLong);
        });

        test('the text before the value of an update: or a notify:', () async {
          for (final (String verb, String value) in [
            ('update:', '@alice v'),
            ('update:', '@alice ${'v' * 300000}'),
            ('notify:@bob:', '@alice:v'),
            ('notify:@bob:', '@alice:${'v' * 300000}'),
          ]) {
            final int valueLength = value.lastIndexOf(RegExp('[ :]'));
            final int length = 262144 + value.length - valueLength - 1;
            expect(await answer(filled(verb, value, length)),
                startsWith('error:AT0016-'),
                reason: 'it is read, and its key is too long for a key');
            expect(await answer(filled(verb, value, length + 1)), tooLong);
          }
        });

        test("JSON is a value, but for a from:'s", () async {
          final String filler = 'x' * 300000;
          expect(
              await answer('enroll:list:{"enrollmentStatusFilter":["pending"],'
                  '"filler":"$filler"}'),
              startsWith('data:'));
          expect(
              await answer(
                  'batch:[{"id":1,"command":"update:phone.wavi@alice $filler"}]'),
              startsWith('data:[{"id":1,"response":{"data":"'));
          expect(
              await answer('from:@alice:clientConfig:{"filler":"$filler"}'),
              tooLong);
        });
      });

      test('a key too long to store is refused at once', () async {
        final Stopwatch clock = Stopwatch()..start();

        expect(await answer('update:${'k' * 60000}!@alice v'),
            startsWith('error:AT0016-'));

        expect(clock.elapsedMilliseconds, lessThan(1000));
      });

      test(
          "Everything before a long command's value fits within the first "
          '262,144 characters', () async {
        await expectRefused('update:ttl:60000:dataSignature:${'s' * 150000}'
            ':${'k' * 150000}@alice v');
      });

      group('The scopes public: and cached: are read only as written:', () {
        for (final String command in [
          'update:PUBLIC:phone.wavi@alice v',
          'update:meta:Public:phone.wavi@alice:ttl:60000',
          'delete:CACHED:@bob:phone.wavi@alice',
          'llookup:PUBLIC:phone.wavi@alice',
          'lookup:PUBLIC:phone.wavi@bob',
          'notify:@bob:PUBLIC:phone.wavi@alice:v',
        ]) {
          test(command, () async {
            await keyValueStore.put(
                'public:phone.wavi@alice', AtData()..data = 'held');
            await expectRefused(command);
          });
        }
      });

      group('Any other word of a command means the same in any letter case:',
          () {
        test('update:TTL:60000:phone.wavi@alice v', () async {
          expect(await answer('update:TTL:60000:phone.wavi@alice v'),
              startsWith('data:'));
          expect((await keyValueStore.getMeta('phone.wavi@alice'))!.ttl, 60000);
        });

        test('scan:showHidden:TRUE', () async {
          await keyValueStore.put(
              'public:__hidden.wavi@alice', AtData()..data = 'v');
          expect(await answer('scan'), isNot(contains('__hidden.wavi')),
              reason: 'control: it is hidden');

          expect(await answer('scan:showHidden:TRUE'),
              contains('public:__hidden.wavi@alice'));
        });

        test('lookup:bypassCache:TRUE:phone.wavi@bob', () async {
          await keyValueStore.put(
              'cached:@alice:phone.wavi@bob',
              AtData()
                ..data = 'cached'
                ..metaData = (AtMetaData()..ttr = -1));
          when(() => atDirectory.findSecondary(bob)).thenAnswer(
              (_) async => at_lookup.SecondaryAddress(bobHost, bobPort));
          when(() => mockOutboundConnection.write('lookup:all:phone.wavi@bob\n'))
              .thenAnswer((_) async {
            final AtData record = AtData()
              ..data = 'fresh'
              ..metaData = bobOriginalPublicKeyAtData.metaData;
            final String fresh = SecondaryUtil.prepareResponseData(
                'all', record,
                key: '@alice:phone.wavi@bob')!;
            socketOnDataFn('data:$fresh\n@alice@'.codeUnits);
          });
          expect(await answer('lookup:phone.wavi@bob'), 'data:cached\n@alice@',
              reason: 'control: it is answered from the cache');

          expect(await answer('lookup:bypassCache:TRUE:phone.wavi@bob'),
              'data:fresh\n@alice@');
        });
      });

      group('A scope is read only where a scope can be:', () {
        const String key = '@republic:phone.wavi@alice';

        setUp(() async {
          await keyValueStore.put(key, AtData()..data = 'held');
        });

        test('llookup:$key', () async {
          expect(await answer('llookup:$key'), 'data:held\n@alice@');
        });

        test('delete:$key', () async {
          expect(await answer('delete:$key'), startsWith('data:'));
          expect(await keyValueStore.exists(key), isFalse);
        });

        test('notify:@bob:publicity.wavi@alice:v', () async {
          expect(await answer('notify:@bob:publicity.wavi@alice:v'),
              startsWith('data:'));

          final AtNotification sent = (await notifStore.iterate().toList())
              .singleWhere((n) => n.type == NotificationType.sent);
          expect(sent.toAtSign, '@bob');
          expect(sent.notification, '@bob:publicity.wavi@alice');
          expect(sent.atMetadata!.isEncrypted, isTrue);
        });
      });

      group("A key's name may be one letter:", () {
        setUp(() async {
          await keyValueStore.put('@bob:x@alice', AtData()..data = 'held');
        });

        for (final String command in [
          'update:@bob:x@alice v',
          'update:meta:@bob:x@alice:ttl:60000',
          'llookup:@bob:x@alice',
          'notify:@bob:x@alice:v',
          'delete:@bob:x@alice',
        ]) {
          test(command, () async {
            expect(await answer(command), startsWith('data:'));
          });
        }
      });

      group('A key holds no blank:', () {
        for (final String command in [
          'llookup:my key.wavi@alice',
          'lookup:my key.wavi@bob',
          'delete:my key.wavi@alice',
          'update:meta:my key.wavi@alice:ttl:60000',
          'update:my key.wavi@alice v',
          'plookup:my key.wavi@bob',
          'notify:@bob:my key.wavi@alice:v',
          'notify:@bob:my\u2009key.wavi@alice:v',
          'llookup:  @alice',
          'notify:@bob:  @alice:v',
        ]) {
          test(command, () async {
            await keyValueStore.put(
                'mykey.wavi@alice', AtData()..data = 'held');
            await expectRefused(command);
          });
        }
      });

      test('A number of 18 digits is read', () async {
        expect(await answer('sync:from:999999999999999999'), 'data:[]\n@alice@');
      });

      group('Text that a command has no place for is a syntax error:', () {
        for (final String command in [
          'enroll:list:pending',
          'enroll:list:',
          'notify:list phone',
          'notify:list:2026-foo',
          'notify:remove:abc def',
          'sync:from:5:limit:x',
          'scan:bogus:scan',
        ]) {
          test(command, () async {
            await notifStore.put(
                'abc',
                (AtNotificationBuilder()
                      ..id = 'abc'
                      ..type = NotificationType.received
                      ..notification = '@alice:phone.wavi@bob')
                    .build());
            await expectRefused(command);
          });
        }
      });

      group("The colon before enroll's parameters may be left out:", () {
        for (final String command in [
          'enroll:list:{"enrollmentStatusFilter":["pending"]}',
          'enroll:list{"enrollmentStatusFilter":["pending"]}',
        ]) {
          test(command, () async {
            await OtpVerbHandler(keyValueStore)
                .savePasscode('123ABC', ttl: 60000, isSpp: false);
            inboundConnection.metadata.sessionID = 'requester';
            await DefaultVerbExecutor().execute(
                'enroll:request${jsonEncode({
                      'appName': 'wavi',
                      'deviceName': 'pixel',
                      'namespaces': {'wavi': 'rw'},
                      'otp': '123ABC',
                      'apkamPublicKey': 'a public key',
                      'encryptedAPKAMSymmetricKey': 'a key',
                    })}',
                inboundConnection,
                verbs);
            final Map requested =
                decodeResponse(inboundConnection.lastWrittenData!);
            final String id = requested['enrollmentId'];

            final Map listed = decodeResponse(await answer(command));

            expect(listed.keys.single, startsWith(id));
          });
        }
      });

      test('A notify:list filter is everything after the dates', () async {
        for (final String name in ['phone', 'email']) {
          await notifStore.put(
              name,
              (AtNotificationBuilder()
                    ..id = name
                    ..type = NotificationType.received
                    ..fromAtSign = '@bob'
                    ..toAtSign = '@alice'
                    ..notification = '@alice:$name.wavi@bob')
                  .build());
        }

        final String listed = await answer('notify:list:@alice:phone');

        expect(
            (jsonDecode(listed.substring('data:'.length, listed.indexOf('\n')))
                    as List)
                .map((n) => n['key']),
            ['@alice:phone.wavi@bob']);
      });

      test('keys: answers only keys:get:keyName:', () async {
        await expectRefused('keys:put:self:namespace:wavi:keyName:myKey v');
      });

      group("An update: names the key's owner:", () {
        for (final String command in [
          'update:phone.wavi v',
          'update:public:phone.wavi v',
          'update:@bob:phone.wavi v',
          'update:configkey v',
          'update:_foo v',
        ]) {
          test(command, () async => await expectRefused(command));
        }
      });

      group("A notify: carries a value only after the key's owner:", () {
        for (final String command in [
          'notify:@bob:phone.wavi:hello',
          'notify:@bob:phone.wavi::hello',
          'notify:@bob:phone.wavi:me@example.com hi',
        ]) {
          test(command, () async => await expectRefused(command));
        }
      });

      group('JSON that does not decode, or is not of the shape its verb '
          'takes, is a syntax error:', () {
        for (final String command in [
          'update:json:{',
          'update:json:{"atKey":1,"value":"v"}',
          'update:json:{"atKey":"phone.wavi","sharedBy":"@alice","value":"v"}',
          'update:json:{"atKey":"phone.wavi","value":"v","metadata":[]}',
          'batch:[1',
          'batch:[1]',
          'enroll:list:{',
          'enroll:list:{"enrollmentStatusFilter":["unheard of"]}',
          'enroll:list:{"enrollmentStatusFilter":"pending"}',
          'enroll:revoke:{"enrollmentId":5}',
          'enroll:request:{"appName":["wavi"]}',
          'enroll:request:{"namespaces":{"wavi":1}}',
          'from:@alice:clientConfig:{',
          'from:@alice:clientConfig:{"version":"3.0.0"}}',
        ]) {
          test(command, () async => await expectRefused(command));
        }
      });

      test('The key of an update:json: holds no white space', () async {
        for (final String key in ['my key.wavi', '  ', r'my\rkey.wavi']) {
          await expectRefused('update:json:{"atKey":"$key",'
              '"sharedBy":"@alice","value":"v","metadata":{"isPublic":false,'
              '"isBinary":false,"isEncrypted":false}}');
        }
      });

      test('JSON that holds a line terminator is a syntax error', () async {
        for (final String command in [
          'update:json:{"atKey":"phone.wavi",\r"sharedBy":"@alice"}',
          'batch:[{"id":1,\u2028"command":"update:phone.wavi@alice v"}]',
          'enroll:list:{\r"enrollmentStatusFilter":["pending"]}',
        ]) {
          await expectRefused(command);
        }
      });
    });
  }
}
