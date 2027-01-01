import 'dart:io';

import 'package:at_secondary/src/gate/gatekeeper.dart';
import 'package:at_secondary/src/server/at_secondary_config.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:at_secondary/src/server/at_security_context_impl.dart';
import 'package:at_secondary/src/server/server_context.dart';
import 'package:at_secondary/src/verb/executor/default_verb_executor.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

const String _certs =
    '../../tools/build_virtual_environment/ve_base/contents/atsign/secondary/base/certs';

/// The keystores an atServer can be started over, in the order a test file must
/// start them: the atServer keeps the persistence factory of a SQLite start,
/// which does not take a Hive configuration.
const List<String> startableBackends = ['hive', 'sqlite'];

/// @alice's atServer itself, not yet started, over an empty [backend] keystore.
/// It is stopped, and the shipped config put back, when the test ends.
Future<AtSecondaryServerImpl> newAtServer(String backend) async {
  final Directory root = await Directory.systemTemp.createTemp('gate_server');
  final YamlMap? shipped = AtSecondaryConfig.configYamlMap;
  AtSecondaryConfig.configYamlMap = YamlMap.wrap({
    ...shipped!,
    'persistence': {'backend': backend, 'storageRoot': root.path},
    'hive': {
      ...shipped['hive'] as YamlMap,
      'storagePath': '${root.path}/hive',
      'commitLogPath': '${root.path}/commitLog',
      'accessLogPath': '${root.path}/accessLog',
      'notificationStoragePath': '${root.path}/notificationLog',
    },
    'security': {
      ...shipped['security'] as YamlMap,
      'certificateChainLocation': '$_certs/fullchain.pem',
      'privateKeyLocation': '$_certs/privkey.pem',
      'certificateChainLocationMtls': '$_certs/mtls/fullchain.pem',
      'privateKeyLocationMtls': '$_certs/mtls/privkey.pem',
      'trustedCertificateLocation': '$_certs/cacert.pem',
    },
  });
  final AtSecondaryServerImpl atServer = AtSecondaryServerImpl.getInstance()
    ..setServerContext(AtSecondaryContext()
      ..port = 0
      ..currentAtSign = '@alice'
      ..securityContext = AtSecurityContextImpl())
    ..setExecutor(DefaultVerbExecutor());
  addTearDown(() async {
    await atServer.stop();
    atServer.gatekeeper = Gatekeeper();
    AtSecondaryConfig.configYamlMap = shipped;
    await root.delete(recursive: true);
  });
  return atServer;
}
