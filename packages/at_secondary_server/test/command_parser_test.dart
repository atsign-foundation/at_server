import 'dart:convert';

import 'package:at_secondary/src/verb/syntax/command_parser.dart';
import 'package:test/test.dart';

const String time = '2026-01-02T03:04:05Z';
const String thirtySix = 'abcdefghijklmnopqrstuvwxyz-0123_4567';
const String eighteenDigits = '999999999999999999';
const String nineteenDigits = '1000000000000000000';
const String fifteenDigits = '999999999999999';
const String sixteenDigits = '1000000000000000';
const List<String> lineTerminators = ['\n', '\r', '\u2028', '\u2029'];

/// Every element of `metadata`, in its order, with the field it becomes.
const List<(String, String, String)> metadata = [
  ('ttl', '5', 'ttl'),
  ('ttb', '0', 'ttb'),
  ('ttr', '-1', 'ttr'),
  ('ccd', 'true', 'ccd'),
  ('cAt', time, 'createdAt'),
  ('uAt', '2026-01-02T03:04:05.123456Z', 'updatedAt'),
  ('eAt', time, 'expiresAt'),
  ('aAt', time, 'availableAt'),
  ('dataSignature', 'aGk=', 'dataSignature'),
  ('sharedKeyStatus', 'cached', 'sharedKeyStatus'),
  ('isBinary', 'false', 'isBinary'),
  ('isEncrypted', 'true', 'isEncrypted'),
  ('sharedKeyEnc', 'a/b+c=', 'sharedKeyEnc'),
  ('pubKeyCS', 'abc', 'pubKeyCS'),
  ('pubKeyHash', 'def', 'pubKeyHash'),
  ('hashingAlgo', 'sha256', 'hashingAlgo'),
  ('encoding', 'base64', 'encoding'),
  ('encKeyName', 'k.wavi', 'encKeyName'),
  ('encAlgo', 'AES/CTR', 'encAlgo'),
  ('ivNonce', 'null', 'ivNonce'),
  ('skeEncKeyName', 'x', 'skeEncKeyName'),
  ('skeEncAlgo', 'y', 'skeEncAlgo'),
  ('immutable', 'false', 'immutable'),
  ('appMetadata', '{"a","b"}', 'appMetadata'),
];

final String allMetadata =
    metadata.map((element) => ':${element.$1}:${element.$2}').join();

final Map<String, String> allMetadataFields = {
  for (final (_, value, field) in metadata) field: value
};

/// A command of each verb, with the fields it sends.
final Map<CommandVerb, Map<String, Map<String, String>>> accepted = {
  CommandVerb.from: {
    'from:@alice': {'atSign': '@alice'},
    'from:alice': {'atSign': 'alice'},
    'from:@alice:clientConfig:{"version":"3.0"}': {
      'atSign': '@alice',
      'clientConfig': '{"version":"3.0"}',
    },
    'from:@alice:CLIENTCONFIG:{}': {'atSign': '@alice', 'clientConfig': '{}'},
  },
  CommandVerb.to: {
    'to:@bob': {'atSign': '@bob'},
    'to:bob': {'atSign': 'bob'},
  },
  CommandVerb.cram: {
    'cram:ab12': {'digest': 'ab12'},
    'cram:a b:c@d': {'digest': 'a b:c@d'},
  },
  CommandVerb.pkam: {
    'pkam:QUJD+/=': {'signature': 'QUJD+/='},
    'pkam:signingAlgo:RSA2048:hashingAlgo:sha256:enrollmentId:4a-b:QUJD=': {
      'signingAlgo': 'rsa2048',
      'hashingAlgo': 'sha256',
      'enrollmentId': '4a-b',
      'signature': 'QUJD=',
    },
    'pkam:signingAlgo:ecc_secp256r1:x': {
      'signingAlgo': 'ecc_secp256r1',
      'signature': 'x',
    },
    'pkam:signingAlgo:mldsa65:hashingAlgo:sha512:x': {
      'signingAlgo': 'mldsa65',
      'hashingAlgo': 'sha512',
      'signature': 'x',
    },
    'pkam:enrollmentId': {'signature': 'enrollmentId'},
  },
  CommandVerb.pol: {'pol': {}},
  CommandVerb.update: {
    'update:phone.wavi@alice v': {
      'atKey': 'phone.wavi',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:x@alice v': {'atKey': 'x', 'atSign': 'alice', 'value': 'v'},
    'update:@bob:phone@alice a:b @c {d': {
      'forAtSign': 'bob',
      'atKey': 'phone',
      'atSign': 'alice',
      'value': 'a:b @c {d',
    },
    'update:public:phone@alice  v': {
      'publicScope': 'public',
      'atKey': 'phone',
      'atSign': 'alice',
      'value': ' v',
    },
    'update$allMetadata:public:phone@alice v': {
      ...allMetadataFields,
      'publicScope': 'public',
      'atKey': 'phone',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:TTL:$eighteenDigits:CCD:TRUE:phone@alice v': {
      'ttl': eighteenDigits,
      'ccd': 'true',
      'atKey': 'phone',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:nc:phone@alice v': {
      'noCommit': '',
      'atKey': 'phone',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:ttl@alice v': {'atKey': 'ttl', 'atSign': 'alice', 'value': 'v'},
    'update:meta@alice v': {'atKey': 'meta', 'atSign': 'alice', 'value': 'v'},
    'update:nc@alice v': {'atKey': 'nc', 'atSign': 'alice', 'value': 'v'},
    'update:public@alice v': {
      'atKey': 'public',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:PUBLIC@alice v': {
      'atKey': 'PUBLIC',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:public{@alice v': {
      'atKey': 'public{',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:\u{1F984}@alice v': {
      'atKey': '\u{1F984}',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:PrivateKey:at_pkam_publickey MIIB': {
      'atKey': 'privatekey:at_pkam_publickey',
      'value': 'MIIB',
    },
    'update:isEncrypted:false:privatekey:at_pkam_publickey MIIB': {
      'isEncrypted': 'false',
      'atKey': 'privatekey:at_pkam_publickey',
      'value': 'MIIB',
    },
    'update:json:{"atKey":"phone"}': {'json': '{"atKey":"phone"}'},
    'update:nc:json:{"atKey":"phone"}': {
      'noCommit': '',
      'json': '{"atKey":"phone"}',
    },
    'update:json@alice v': {'atKey': 'json', 'atSign': 'alice', 'value': 'v'},
    'update:expect:none:phone@alice v': {
      'expect': 'none',
      'atKey': 'phone',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:NC:EXPECT:NONE$allMetadata:public:phone@alice v': {
      'noCommit': '',
      'expect': 'none',
      ...allMetadataFields,
      'publicScope': 'public',
      'atKey': 'phone',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:expect:0:@bob:phone@alice v': {
      'expect': '0',
      'forAtSign': 'bob',
      'atKey': 'phone',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:expect:$fifteenDigits:expect@alice v': {
      'expect': fifteenDigits,
      'atKey': 'expect',
      'atSign': 'alice',
      'value': 'v',
    },
    'update:expect@alice v': {
      'atKey': 'expect',
      'atSign': 'alice',
      'value': 'v',
    },
  },
  CommandVerb.updateMeta: {
    'update:meta:x@alice': {'atKey': 'x', 'atSign': 'alice'},
    'update:meta:public:phone@alice$allMetadata': {
      'publicScope': 'public',
      'atKey': 'phone',
      'atSign': 'alice',
      ...allMetadataFields,
    },
    'update:meta:nc:@bob:phone@alice:ttl:5': {
      'noCommit': '',
      'forAtSign': 'bob',
      'atKey': 'phone',
      'atSign': 'alice',
      'ttl': '5',
    },
  },
  CommandVerb.delete: {
    'delete:x@alice': {'atKey': 'x', 'atSign': 'alice'},
    'delete:phone': {'atKey': 'phone'},
    'delete:dAt:$time:nc:FORCE:priority:High:cached:public:phone@alice': {
      'deletedAt': time,
      'noCommit': '',
      'force': 'force',
      'priority': 'high',
      'isCached': 'true',
      'isPublic': 'true',
      'atKey': 'phone',
      'atSign': 'alice',
    },
    'delete:@republic:phone@alice': {
      'forAtSign': 'republic',
      'atKey': 'phone',
      'atSign': 'alice',
    },
    'delete:cached:@bob:phone@alice': {
      'isCached': 'true',
      'forAtSign': 'bob',
      'atKey': 'phone',
      'atSign': 'alice',
    },
    'delete:force@alice': {'atKey': 'force', 'atSign': 'alice'},
    'delete:privatekey:at_secret': {'atKey': 'privatekey:at_secret'},
  },
  CommandVerb.lookup: {
    'lookup:x@bob': {'atKey': 'x', 'atSign': 'bob'},
    'lookup:bypassCache:TRUE:Meta:phone@bob': {
      'bypassCache': 'true',
      'operation': 'meta',
      'atKey': 'phone',
      'atSign': 'bob',
    },
    'lookup:all:x@bob': {'operation': 'all', 'atKey': 'x', 'atSign': 'bob'},
    'lookup:all@bob': {'atKey': 'all', 'atSign': 'bob'},
    'lookup:cached:public:phone@bob': {
      'atKey': 'cached:public:phone',
      'atSign': 'bob',
    },
    'lookup:@alice:phone@bob': {'atKey': '@alice:phone', 'atSign': 'bob'},
    'lookup:Private:phone@bob': {'atKey': 'Private:phone', 'atSign': 'bob'},
    'lookup:local:phone@bob': {'atKey': 'local:phone', 'atSign': 'bob'},
  },
  CommandVerb.plookup: {
    'plookup:x@bob': {'atKey': 'x', 'atSign': 'bob'},
    'plookup:bypassCache:false:all:phone@bob': {
      'bypassCache': 'false',
      'operation': 'all',
      'atKey': 'phone',
      'atSign': 'bob',
    },
  },
  CommandVerb.llookup: {
    'llookup:phone@alice': {'atKey': 'phone', 'atSign': 'alice'},
    'llookup:META:cached:public:x@alice': {
      'operation': 'meta',
      'isCached': 'true',
      'isPublic': 'true',
      'atKey': 'x',
      'atSign': 'alice',
    },
    'llookup:all:@uncached:phone@alice': {
      'operation': 'all',
      'forAtSign': 'uncached',
      'atKey': 'phone',
      'atSign': 'alice',
    },
    'llookup:private:blocklist@alice': {
      'atKey': 'private:blocklist',
      'atSign': 'alice',
    },
    'llookup:private@alice': {'atKey': 'private', 'atSign': 'alice'},
  },
  CommandVerb.scan: {
    'scan': {},
    r'scan .*\.wavi:@x': {'regex': r'.*\.wavi:@x'},
    'scan:CL:showHidden:True:@bob:page:2 .wavi': {
      'commitLog': '',
      'showhidden': 'true',
      'forAtSign': '@bob',
      'page': '2',
      'regex': '.wavi',
    },
  },
  CommandVerb.notify: {
    'notify:@bob:x@alice': {
      'forAtSign': 'bob',
      'atKey': 'x',
      'atSign': 'alice',
    },
    'notify:id:$thirtySix:UPDATE:messageType:Key:priority:low:strategy:latest'
        ':latestN:3:notifier:@x:ttln:5:eAtn:$time:EPH$allMetadata'
        ':@bob:phone@alice:a value: with @ and :': {
      'id': thirtySix,
      'operation': 'update',
      'messageType': 'key',
      'priority': 'low',
      'strategy': 'latest',
      'latestN': '3',
      'notifier': '@x',
      'ttln': '5',
      'notificationExpiresAt': time,
      'ephemeral': 'eph',
      ...allMetadataFields,
      'forAtSign': 'bob',
      'atKey': 'phone',
      'atSign': 'alice',
      'value': 'a value: with @ and :',
    },
    'notify:delete:strategy:all:@bob:phone@alice': {
      'operation': 'delete',
      'strategy': 'all',
      'forAtSign': 'bob',
      'atKey': 'phone',
      'atSign': 'alice',
    },
    'notify:@bob:my key@alice:v': {
      'forAtSign': 'bob',
      'atKey': 'my key',
      'atSign': 'alice',
      'value': 'v',
    },
    'notify:@bob:  @alice': {
      'forAtSign': 'bob',
      'atKey': '  ',
      'atSign': 'alice',
    },
    'notify:@bob:phone:hello': {'forAtSign': 'bob', 'atKey': 'phone:hello'},
    'notify:@bob:phone::hello': {'forAtSign': 'bob', 'atKey': 'phone::hello'},
    'notify:@bob:PUBLIC:a b\r\u2028@alice:v': {
      'forAtSign': 'bob',
      'atKey': 'PUBLIC:a b\r\u2028',
      'atSign': 'alice',
      'value': 'v',
    },
    'notify:id:a:messageType:TEXT:@bob:one\ntwo::three @x': {
      'id': 'a',
      'messageType': 'text',
    },
    'notify:messageType:text:': {'messageType': 'text'},
  },
  CommandVerb.notifyList: {
    'notify:list': {},
    'notify:list:@bob:phone wavi': {'regex': '@bob:phone wavi'},
    'notify:list:2026': {'regex': '2026'},
    'notify:list:2026-01-02': {'fromDate': '2026-01-02'},
    'notify:list:2026-01-02:.wavi': {
      'fromDate': '2026-01-02',
      'regex': '.wavi',
    },
    'notify:list:2026-01-02:2026-12-31:a:b': {
      'fromDate': '2026-01-02',
      'toDate': '2026-12-31',
      'regex': 'a:b',
    },
  },
  CommandVerb.notifyStatus: {
    'notify:status:a-1_B': {'notificationId': 'a-1_B'},
  },
  CommandVerb.notifyFetch: {
    'notify:fetch:${thirtySix}89': {'notificationId': '${thirtySix}89'},
  },
  CommandVerb.notifyRemove: {
    'notify:remove:a-1_B': {'id': 'a-1_B'},
  },
  CommandVerb.monitor: {
    'monitor': {},
    'monitor a:b @c': {'regex': 'a:b @c'},
    'monitor:STRICT:selfnotifications:multiplexed:5 .wavi': {
      'strict': 'strict',
      'selfNotifications': 'selfNotifications',
      'multiplexed': 'multiplexed',
      'epochMillis': '5',
      'regex': '.wavi',
    },
  },
  CommandVerb.syncFrom: {
    'sync:from:-1': {'from_commit_seq': '-1'},
    'sync:from:5:limit:10:skipDeletesUntil:3:a:b c': {
      'from_commit_seq': '5',
      'limit': '10',
      'skipDeletesUntil': '3',
      'regex': 'a:b c',
    },
    'sync:from:5:limits': {'from_commit_seq': '5', 'regex': 'limits'},
  },
  CommandVerb.batch: {
    'batch:[{"id":1,"command":"scan"}]': {
      'json': '[{"id":1,"command":"scan"}]',
    },
    'batch: []': {'json': ' []'},
  },
  CommandVerb.enroll: {
    'enroll:request:{"a":1}': {
      'operation': 'request',
      'enrollParams': '{"a":1}'
    },
    'enroll:request{"a":1}': {
      'operation': 'request',
      'enrollParams': '{"a":1}'
    },
    'enroll:revoke:FORCE:{}': {
      'operation': 'revoke',
      'force': 'force',
      'enrollParams': '{}',
    },
    'enroll:revoke:force{}': {
      'operation': 'revoke',
      'force': 'force',
      'enrollParams': '{}',
    },
    'enroll:list': {'operation': 'list'},
    'enroll:list: {}': {'operation': 'list', 'enrollParams': ' {}'},
    'enroll:listns:force': {'operation': 'listns', 'listNamespace': 'force'},
    'enroll:infons:my @wavi,x': {
      'operation': 'infons',
      'listNamespace': 'my @wavi,x',
    },
    for (final operation in [
      'approve', 'deny', 'unrevoke', 'fetch', 'delete', 'update', 'link', //
    ])
      'enroll:$operation:{}': {'operation': operation, 'enrollParams': '{}'},
  },
  CommandVerb.otp: {
    'otp:get': {'operation': 'get'},
    'otp:get:TTL:5': {'operation': 'get', 'ttl': '5'},
    'otp:put:ab_123:ttl:5': {'operation': 'put', 'otp': 'ab_123', 'ttl': '5'},
    'otp:list': {'operation': 'list'},
    'otp:delete:SPP': {'operation': 'delete', 'otp': 'spp'},
    'otp:delete:sppabc': {'operation': 'delete', 'otp': 'sppabc'},
  },
  CommandVerb.keys: {
    'keys:get:keyname:abc.x.__manage@alice': {
      'operation': 'get',
      'keyName': 'abc.x.__manage@alice',
    },
  },
  CommandVerb.config: {
    'config:block:show': {'operation': 'show'},
    'config:block:add:@bob @colin': {
      'operation': 'add',
      'atSign': '@bob @colin',
    },
    'config:block:remove:@bob': {'operation': 'remove', 'atSign': '@bob'},
    'config:set:autoNotify=TRUE': {
      'setOperation': 'set',
      'configNew': 'autoNotify=true',
    },
    'config:set:inboundMaxLimit=$eighteenDigits': {
      'setOperation': 'set',
      'configNew': 'inboundMaxLimit=$eighteenDigits',
    },
    'config:reset:autoNotify': {
      'setOperation': 'reset',
      'configNew': 'autoNotify',
    },
    'config:print:autoNotify': {
      'setOperation': 'print',
      'configNew': 'autoNotify',
    },
  },
  CommandVerb.stats: {
    'stats': {},
    'stats:1': {'statId': '1'},
    'stats:3': {'statId': '3'},
    'stats:3,15,$eighteenDigits': {'statId': '3,15,$eighteenDigits'},
    'stats:3:a:b c': {'statId': '3', 'regex': 'a:b c'},
    'stats:15:.wavi': {'statId': '15', 'regex': '.wavi'},
  },
  CommandVerb.info: {
    'info': {},
    'info:brief': {},
    'info:mtls': {},
    'info:mtlsbrief': {},
  },
  CommandVerb.noop: {
    'noop:0': {'delayMillis': '0'},
    'noop:000000000000000001': {'delayMillis': '000000000000000001'},
  },
};

/// Commands each verb takes and refuses.
final Map<CommandVerb, List<String>> refused = {
  CommandVerb.from: [
    'from:',
    'from:@',
    'from:@a@b',
    'from:@alice:clientConfig:x',
    'from:@alice:clientConfig:',
    'from:@alice:clientConfig',
    'from:@alice bob',
    for (final end in lineTerminators) 'from:@alice:clientConfig:{$end}',
  ],
  CommandVerb.to: ['to:', 'to:@', 'to:@a@b', 'to:@a:b', 'to:a b'],
  CommandVerb.cram: ['cram:', 'cram:a\rb'],
  CommandVerb.pkam: [
    'pkam:',
    'pkam:enrollmentId:a:b:SIG',
    'pkam:enrollmentId:a b:SIG',
    'pkam:SIG@a',
    'pkam:signingAlgo:rsa4096:SIG',
    'pkam:hashingAlgo:sha256:signingAlgo:rsa2048:SIG',
    'pkam:signingAlgo:rsa2048:',
  ],
  CommandVerb.update: [
    'update:phone@alice',
    'update:phone@alice ',
    'update:PUBLIC:phone@alice v',
    'update:cached:phone@alice v',
    'update:ttl:x:phone@alice v',
    'update:ttl:-1:phone@alice v',
    'update:ttb:-1:phone@alice v',
    'update:ttr:-2:phone@alice v',
    'update:ttl:$nineteenDigits:phone@alice v',
    'update:ttl:0000000000000000001:phone@alice v',
    'update:ttb:5:ttl:5:phone@alice v',
    'update:ttl:5:ttl:5:phone@alice v',
    'update:ccd:yes:phone@alice v',
    'update:cAt:2026-01-02t03:04:05Z:phone@alice v',
    'update:cAt:2026-01-02T03:04:05.Z:phone@alice v',
    'update:cAt:2026-01-02T03:04:05:phone@alice v',
    'update:dataSignature::phone@alice v',
    'update:@bob:privatekey:at_pkam_publickey v',
    'update:public:privatekey:at_pkam_publickey v',
    'update:privatekey:at_pkam_publickey@alice v',
    'update:privatekey:other v',
    'update:json:x',
    'update:json:[]',
    'update:ttl:5:json:{}',
    'update: v',
    'update:pho\rne@alice v',
    'update:pho\u00a0ne@alice v',
    'update:  @alice v',
    'update:phone v',
    'update:public:phone v',
    'update:@bob:phone v',
    'update:ttl v',
    'update:meta v',
    'update:nc v',
    'update:json v',
    'update:my key@alice v',
    'update:configkey v',
    'update:_foo v',
    'update:expect:latest:phone@alice v',
    'update:expect:nonesuch:phone@alice v',
    'update:expect::phone@alice v',
    'update:expect:-1:phone@alice v',
    'update:expect:1.5:phone@alice v',
    'update:expect:01:phone@alice v',
    'update:expect:00:phone@alice v',
    'update:expect:$sixteenDigits:phone@alice v',
    'update:expect:0@alice v',
    'update:expect:0',
    'update:expect:0:phone v',
    'update:expect:0:expect:0:phone@alice v',
    'update:expect:0:nc:phone@alice v',
    'update:ttl:5:expect:0:phone@alice v',
    'update:expect:0:json:{}',
    'update:json:expect:0:{}',
    'update:expect:0:meta:phone@alice v',
    'update:expect:none:privatekey:at_pkam_publickey v',
    'update:expect:none:ttl:5:PRIVATEKEY:at_pkam_publickey v',
    for (final end in lineTerminators) ...[
      'update:phone@alice a${end}b',
      'update:phone@alice $end',
      'update:json:{$end}',
    ],
  ],
  CommandVerb.updateMeta: [
    'update:meta:phone',
    'update:meta:nc',
    'update:meta:my key@alice',
    'update:meta:  @alice',
    'update:meta:Public:phone@alice',
    'update:meta:ttl:5:phone@alice',
    'update:meta:phone@alice:ttl',
    'update:meta:phone@alice v',
  ],
  CommandVerb.delete: [
    'delete:',
    'delete:PUBLIC:phone@alice',
    'delete:CACHED:@bob:phone@alice',
    'delete:privatekey:at_secret@alice',
    'delete:@bob:privatekey:at_secret',
    'delete:priority:urgent:phone@alice',
    'delete:force:dAt:$time:phone@alice',
    'delete:phone@alice v',
    'delete:my key@alice',
    'delete:  @alice',
  ],
  CommandVerb.lookup: [
    'lookup:@bob',
    'lookup:phone',
    'lookup:PUBLIC:phone@bob',
    'lookup:CACHED:phone@bob',
    'lookup:@carol:public:phone@bob',
    'lookup:@carol@bob',
    'lookup:foo:phone@bob',
    'lookup:bypassCache:yes:phone@bob',
    'lookup:pho\rne@bob',
    'lookup:phone@bob:x',
    'lookup:my key@bob',
    'lookup:  @bob',
    'lookup:cached:public: @bob',
  ],
  CommandVerb.plookup: [
    'plookup:public:publickey@bob',
    'plookup:my key@bob',
    'plookup:  @bob',
    'plookup:phone',
    'plookup:all:@bob',
  ],
  CommandVerb.llookup: [
    'llookup:phone',
    'llookup:PUBLIC:phone@alice',
    'llookup:CACHED:public:phone@bob',
    'llookup:foo:bar@alice',
    'llookup:private:@alice',
    'llookup:public:meta:phone@alice',
    'llookup:pho\rne@alice',
    'llookup:my key@alice',
    'llookup:my\u00a0key@alice',
    'llookup:  @alice',
    'llookup:private: @alice',
  ],
  CommandVerb.scan: [
    'scan:',
    'scans',
    'scan:bogus:scan',
    'scan:showhidden:yes',
    'scan:page:$nineteenDigits',
    'scan:@bob:cl',
    'scan:clx',
    'scan a b',
  ],
  CommandVerb.notify: [
    'notify:',
    'notify:@bob',
    'notify:@bob:',
    'notify:@bob::phone@alice',
    'notify:public:phone@alice:v',
    'notify:phone@alice:v',
    'notify:@bob:phone:me@example.com hi',
    'notify:@bob:phone@alice:',
    'notify:id:${thirtySix}8:@bob:phone@alice',
    'notify:id:a.b:@bob:phone@alice',
    'notify:messageType:other:@bob:phone@alice',
    'notify:messageType:text',
    'notify:latestN:$nineteenDigits:@bob:phone@alice',
    'notify:ttln:-5:@bob:phone@alice',
    'notify:strategy:latest:priority:low:@bob:phone@alice',
    'notify:all:@bob:phone@alice:v',
    for (final end in lineTerminators) 'notify:@bob:phone@alice:a${end}b',
  ],
  CommandVerb.notifyList: [
    'notify:list:',
    'notify:list wavi',
    'notify:listing',
    'notify:list:2026-foo',
    'notify:list:2026-1-2',
    'notify:list:2026-20-02',
    'notify:list:2026-01-42',
    'notify:list:2026-01-02x',
    'notify:list:2026-01-02:2026-1',
    'notify:list:2026-01-02:2026-01-03:2026-01-04',
    'notify:list:a\rb',
  ],
  CommandVerb.notifyStatus: [
    'notify:status',
    'notify:status:',
    'notify:status:foo.bar',
  ],
  CommandVerb.notifyFetch: [
    'notify:fetch',
    'notify:fetch:',
    'notify:fetch:a b'
  ],
  CommandVerb.notifyRemove: [
    'notify:remove',
    'notify:remove:',
    'notify:removeX',
    'notify:remove:abc def',
  ],
  CommandVerb.monitor: [
    'monitor:',
    'monitor:x',
    'monitor:multiplexed:strict',
    'monitor:$nineteenDigits',
    'monitors',
    'monitor ',
  ],
  CommandVerb.syncFrom: [
    'sync:from',
    'sync:from:',
    'sync:from:-2',
    'sync:from:$nineteenDigits',
    'sync:from:5:limit:x',
    'sync:from:5:LIMIT:',
    'sync:from:5:skipDeletesUntil:3:limit:10',
    'sync:from:5:',
    'sync:from:5 x',
  ],
  CommandVerb.batch: [
    'batch:',
    'batch:x',
    'batch:{"id":1}',
    for (final end in lineTerminators) 'batch:[$end]',
  ],
  CommandVerb.enroll: [
    'enroll:',
    'enroll:REQUEST:{}',
    'enroll:requests:{}',
    'enroll:request:wavi:{}',
    'enroll:list:pending',
    'enroll:list:',
    'enroll:list:forced',
    'enroll:listns',
    'enroll:listns:',
    'enroll:listns:wavi:x',
    'enroll:listns:wavi{}',
    for (final end in lineTerminators) 'enroll:request:{$end}',
  ],
  CommandVerb.otp: [
    'otp:LIST',
    'otp:list:ttl:5',
    'otp:put',
    'otp:put:',
    'otp:put:abc12',
    'otp:put:abc-123',
    'otp:delete',
    'otp:delete:abc12',
    'otp:delete:spp:ttl:5',
    'otp:get:ttl:$nineteenDigits',
  ],
  CommandVerb.keys: [
    'keys:get',
    'keys:GET:keyName:a',
    'keys:get:self',
    'keys:get:keyName:',
    'keys:get:keyName:a b',
    'keys:put:public:namespace:a:keyName:b v',
    'keys:delete:keyName:a',
  ],
  CommandVerb.config: [
    'config:BLOCK:SHOW',
    'config:block:show ',
    'config:block:add:bob',
    'config:block:add:@bob  @colin',
    'config:block:add:@a@b',
    'config:set:autoNotify',
    'config:set:autoNotify=yes',
    'config:set:autoNotify=true=x',
    'config:set:inboundMaxLimit=-5',
    'config:set:inboundMaxLimit=$nineteenDigits',
    'config:reset:auto_notify',
    'config:print:',
  ],
  CommandVerb.stats: [
    'stats:',
    'stats:0',
    'stats:1,0',
    'stats:1,,2',
    'stats:1,',
    'stats:$nineteenDigits',
    'stats:3:',
    'stats:1:.wavi',
    'stats:3,15:.wavi',
    'stats 1',
  ],
  CommandVerb.info: ['info:', 'info:BRIEF', 'info:briefs', 'info:x'],
  CommandVerb.noop: ['noop:', 'noop:5x', 'noop:-1', 'noop:$nineteenDigits'],
};

void main() {
  test('Given the verbs of the grammar, then each has examples here', () {
    expect(accepted.keys.toSet(), CommandVerb.values.toSet());
    expect({...refused.keys, CommandVerb.pol}, CommandVerb.values.toSet());
  });

  for (final CommandVerb verb in CommandVerb.values) {
    group('Given a command of the verb ${verb.name}', () {
      for (final MapEntry(key: command, value: sent)
          in accepted[verb]!.entries) {
        test(
            'when it is ${jsonEncode(command)}, '
            'then it is read, and each field it does not send is null', () {
          final parsed = parseCommand(command);
          expect(parsed, isA<CommandFields>(),
              reason: parsed is CommandRefusal ? parsed.reason : null);
          expect(parsed.verb, verb);
          expect((parsed as CommandFields).fields,
              {for (final name in verb.fieldNames) name: null, ...sent});
        });
      }

      for (final String command in refused[verb] ?? const <String>[]) {
        test('when it is ${jsonEncode(command)}, then it is refused', () {
          final parsed = parseCommand(command);
          expect(parsed, isA<CommandRefusal>());
          expect(parsed.verb, verb);
        });
      }
    });
  }

  group('Given a command no verb takes', () {
    for (final command in [
      '', 'UPDATE:phone@alice v', 'sync:5', 'stream:init', 'pol:', 'polx', //
      'infox', 'notify', 'update', 'other:x'
    ]) {
      test('when it is "$command", then it is refused and names no verb', () {
        expect(
            parseCommand(command),
            isA<CommandRefusal>()
                .having((refusal) => refusal.verb, 'verb', isNull));
      });
    }
  });

  test(
      'Given JSON that is not complete, '
      'then it is handed on for the JSON decoder to judge', () {
    expect(fieldsOf('update:json:{')['json'], '{');
    expect(fieldsOf('batch:[1')['json'], '[1');
    expect(fieldsOf('enroll:request:{x')['enrollParams'], '{x');
  });

  group('Given a refused command', () {
    test('then the reason is short and holds none of the command\'s text', () {
      for (final MapEntry(key: verb, value: commands) in refused.entries) {
        for (final command in commands) {
          final marked = '${command}qzx\u00a0:@{qzx';
          final parsed = parseCommand(marked);
          if (parsed is! CommandRefusal) continue;
          expect(parsed.reason, isNotEmpty);
          expect(parsed.reason.length, lessThan(100), reason: '$verb');
          expect(parsed.reason, isNot(contains('qzx')));
        }
      }
    });

    for (final (command, reason) in [
      ('other:x', 'expected a verb'),
      ('scan:bogus', 'expected " "'),
      ('noop:x', 'expected a number of at most 18 digits as delayMillis'),
      ('notify:public:phone@alice', 'expected a recipient, ":@" and an atSign'),
      ('to:@a@b', 'expected no more text'),
      ('delete:priority:x:phone', 'expected low/medium/high'),
      (
        'update:expect:x:phone@alice v',
        'expected none, or a version of at most 15 digits, as expect'
      ),
    ]) {
      test('when it is "$command", then the reason is "$reason"', () {
        expect((parseCommand(command) as CommandRefusal).reason, reason);
      });
    }
  });
}

Map<String, String?> fieldsOf(String command) =>
    (parseCommand(command) as CommandFields).fields;
