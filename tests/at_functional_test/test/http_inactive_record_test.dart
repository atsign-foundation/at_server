import 'package:at_functional_test/conf/config_util.dart';
import 'package:at_functional_test/connection/outbound_connection_wrapper.dart';
import 'package:at_lookup/at_lookup.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'http_test.dart' show dartIoHttpClientGet;
import 'pol_peer.dart';

/// Catalogue: features/http/inactive_record.feature
///
/// Each test uses records of its own, named with a part nothing else uses.
/// That an expired record is answered 404 while the atServer still holds it
/// has its unit proof only: over the wire a 404 cannot tell a record withheld
/// from one already removed, so the expired tests here can pass without the
/// handler's check.
void main() {
  final String alice =
      ConfigUtil.getYaml()!['firstAtSignServer']['firstAtSignName'];
  const int ttb = 600000;
  const int ttl = 3000;

  /// The bytes 1, 2, 3 as the atServer stores a binary value.
  const String binaryValue = '\u3501\u3540';

  late SecondaryAddress aliceAddress;
  late OutboundConnectionFactory aliceClient;

  setUpAll(() async {
    aliceAddress = await addressOf(alice);
    aliceClient = await clientOf(alice);
  });

  tearDownAll(() async => await aliceClient.close());

  String unique() => Uuid().v4().substring(0, 8);

  Future<(int, String)> get(String name, [String? returnType]) =>
      dartIoHttpClientGet(Uri.https('${aliceAddress.host}:${aliceAddress.port}',
          '/$name', returnType == null ? null : {'at_rt': returnType}));

  /// Sends [command] as @alice's client and expects it to be accepted.
  Future<void> accepted(String command) async =>
      expect(await send(aliceClient, command), startsWith('data:'),
          reason: command);

  /// A key of @alice's public record [name], deleted at tear-down.
  String held(String name) {
    final String key = 'public:$name$alice';
    addTearDown(() => accepted('delete:$key'));
    return key;
  }

  group('A public record is asked for before its ttb has passed', () {
    for (final String? returnType in [null, 'meta', 'all']) {
      test('GET /soon${returnType == null ? '' : '?at_rt=$returnType'}',
          () async {
        final String run = unique();
        final String key = held('soon-$run');
        await accepted('update:ttb:$ttb:$key 42');

        final (int, String) neverStored = await get('absent-$run', returnType);
        expect(neverStored, (404, '404 Not Found'));
        expect(await get('soon-$run', returnType), neverStored);
      });
    }
  });

  group('A public record is asked for after its ttl has passed', () {
    for (final String? returnType in [null, 'meta', 'all']) {
      test('GET /offer${returnType == null ? '' : '?at_rt=$returnType'}',
          () async {
        final String run = unique();
        final String key = held('offer-$run');
        await accepted('update:ttl:$ttl:$key 42');
        final (int, String) neverStored = await get('absent-$run', returnType);
        expect(neverStored, (404, '404 Not Found'));

        final DateTime deadline =
            DateTime.timestamp().add(const Duration(milliseconds: 3 * ttl));
        (int, String) answer = await get('offer-$run', returnType);
        while (answer.$1 == 200 && DateTime.timestamp().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          answer = await get('offer-$run', returnType);
        }
        expect(answer, neverStored, reason: 'once its ttl has passed');
      });
    }
  });

  test('A binary public record is asked for before its ttb has passed',
      () async {
    final String run = unique();
    final String key = held('logo-$run.png');
    await accepted('update:ttb:$ttb:isBinary:true:$key $binaryValue');

    expect(await get('logo-$run.png'), (404, '404 Not Found'));
  });

  test('A public record is served from the instant its ttb ends', () async {
    final String run = unique();
    final String key = held('soon-$run');
    await accepted('update:ttb:$ttb:$key 42');
    expect(await get('soon-$run'), (404, '404 Not Found'));

    await accepted('update:meta:$key:ttb:0');

    expect(await get('soon-$run'), (200, '42'));
  });

  test('Setting a ttb on a record already served withholds it', () async {
    final String run = unique();
    final String key = held('page-$run');
    await accepted('update:$key old');
    expect(await get('page-$run'), (200, 'old'));

    await accepted('update:ttb:$ttb:$key new');

    expect(await get('page-$run'), (404, '404 Not Found'));
  });
}
