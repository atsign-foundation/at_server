import 'dart:async';

import 'package:at_commons/at_commons.dart';
import 'package:at_persistence_secondary_server/at_persistence_secondary_server.dart';
import 'package:at_secondary/src/server/at_secondary_impl.dart';
import 'package:test/test.dart';

import 'started_at_server.dart';

/// What the atServer itself, once started, holds of atSigns its gate does not
/// reach.
void main() {
  for (final String backend in startableBackends) {
    group('$backend:', () => _testsOn(backend));
  }
}

void _testsOn(String backend) {
  const String bobsCopy = 'cached:@alice:msg.chat@bob';
  const String carolsCopy = 'cached:@alice:msg.chat@carol';

  late AtSecondaryServerImpl atServer;

  setUp(() async {
    atServer = await newAtServer(backend);
    await atServer.start();
  });

  /// Has the atServer hold [names], copies that are never refreshed.
  Future<void> hold(Iterable<String> names) async {
    for (final String name in names) {
      await atServer.keyValueStore.put(
          name,
          AtData()
            ..data = 'v'
            ..metaData = (AtMetaData()..ttr = -1));
    }
  }

  test(
      'Given the atServer itself has started, when its gate closes a namespace,'
      ' then the cached copies there go', () async {
    await hold([bobsCopy]);
    await atServer.gatekeeper.close('chat');
    expect(await atServer.keyValueStore.exists(bobsCopy), isFalse);
  });

  test(
      'Given a cached copy from an atSign not admitted and one from an admitted'
      ' atSign, when the atServer starts, then the first goes, its deletion'
      ' committed, and the second stays', () async {
    await atServer.gatekeeper.close('chat', admit: '@carol'.toAtsign());
    await hold([bobsCopy, carolsCopy]);
    await atServer.stop();

    await atServer.start();
    expect(await atServer.keyValueStore.exists(bobsCopy), isFalse);
    expect(
        atServer.keyValueStore.commitLog!
            .getLatestCommitEntry(bobsCopy)
            ?.operation,
        CommitOp.DELETE);
    expect(await atServer.keyValueStore.exists(carolsCopy), isTrue);
  });

  test(
      'Given the atServer was stopped while it removed the copies a gate change'
      ' put out of reach, when it starts again, then the rest go', () async {
    final List<String> copies = [
      for (int i = 0; i < 5; i++) 'cached:@alice:msg$i.chat@bob',
    ];
    await hold(copies);
    final Completer<void> removing = Completer<void>();
    final Completer<void> stopped = Completer<void>();
    atServer.keyValueStore.preRemoveHooks.add((String key,
        {bool? skipCommit}) async {
      if (!removing.isCompleted) {
        removing.complete();
      }
      await stopped.future;
    });
    final Future<void> change = atServer.gatekeeper.close('chat');
    await removing.future;
    await atServer.stop();
    stopped.complete();
    await change;

    await atServer.start();
    for (final String copy in copies) {
      expect(await atServer.keyValueStore.exists(copy), isFalse, reason: copy);
    }
  });
}
