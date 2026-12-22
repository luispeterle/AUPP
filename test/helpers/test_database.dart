import 'dart:io';

import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/people/spaces.dart';
import 'package:flutter_test/flutter_test.dart';

import '../api/api_server.dart';

/// A new space on the real home server for each test, with what the server
/// gives every space (the Dinzo's categories, the default wallets, the paper
/// money one chosen): the first call in a test starts a server with
/// [Spaces.current], later ones add their space to it. The server stops when
/// the test ends.
class TestDatabaseHelper {
  static StartedApi? _server;

  static Future<void> setupTestDatabase() async {
    SpacePrefs.inMemory = false;
    final space = Spaces.current;
    final server = _server;
    if (server == null) {
      final dir = await Directory.systemTemp.createTemp('teste-banco');
      await createAppDatabase('${dir.path}/$space.db');
      _server = await startApiServer(
        {space: '${dir.path}/$space.db'},
        moreScopes: ['global'],
      );
      await dir.delete(recursive: true);
      addTearDown(() async {
        final s = _server;
        _server = null;
        await s?.stop();
      });
    } else if (!server.spaces.contains(space)) {
      await server.addSpace(space);
    }
    await SpacePrefs.load();
  }

  /// Runs [work] in [space] as its owner: the server lets each person write
  /// only in her own space.
  static Future<T> asOwnerOf<T>(String space, Future<T> Function() work) =>
      _server!.asOwnerOf(space, () => Spaces.runInSpace(space, work));
}
