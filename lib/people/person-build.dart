import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:flutter/foundation.dart';

import 'people.dart';

/// A build of the app for one person (scripts/build-apk-pessoa.sh): her
/// Dinzo connections, name, names and documents and the API key come in it,
/// and on every start the install is hers alone, with nothing to set up and
/// no people to manage on screen. A connection not in the build (someone
/// else's, or a new one of hers) stays out until the next build.
class PersonBuild {
  PersonBuild._();

  /// Comma-separated connection ids; empty in a normal build.
  static const _connections = String.fromEnvironment('AUPP_PESSOA_CONEXOES');
  static const _name = String.fromEnvironment('AUPP_PESSOA_NOME');

  /// Semicolon-separated, as bank statements show them.
  static const _documents = String.fromEnvironment('AUPP_PESSOA_DOCUMENTOS');
  static const _key = String.fromEnvironment('AUPP_PESSOA_CHAVE');

  /// Her id in [People].
  static const id = 'p-build';

  static bool get active => _connections != '';

  /// On start, before anything reads whose things are.
  static Future<void> apply() async {
    if (!active) return;
    await applyWith(
      connections: _connections,
      name: _name,
      documents: _documents,
      key: _key,
    );
  }

  @visibleForTesting
  static Future<void> applyWith({
    required String connections,
    required String name,
    required String documents,
    required String key,
  }) async {
    await People.ensure(id, name.trim().isEmpty ? 'Eu' : name.trim());
    for (final c in connections.split(',')) {
      if (c.trim().isNotEmpty) await People.setConnectionOwner(c.trim(), id);
    }
    // Fixed from the first start: the wallets with no person are hers.
    if (People.locked != id) await People.lock(id);
    final ids = [
      for (final d in documents.split(';'))
        if (d.trim().isNotEmpty) d.trim(),
    ];
    if (ids.isNotEmpty) {
      final config = DinzoSyncService.loadConfig();
      config.selfIdentifiers = ids;
      await DinzoSyncService.saveConfig(config);
    }
    if (key.trim().isNotEmpty && DinzoSyncService.apiKey == null) {
      await DinzoSyncService.setApiKey(key);
    }
  }
}
