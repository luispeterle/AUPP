import 'package:aupp/services/app-platform.dart';
import 'package:aupp/demo/demo-mode.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Secrets in the system's vault (Android Keystore, libsecret on Linux), not
/// in the preferences file, which is plain text on disk. Loaded once at
/// start ([load]) so they can be read without waiting ([cached]). Never in
/// backups, snapshots, logs or the change log.
class Secrets {
  Secrets._();

  static final _logger = Logger.withClass(Secrets);

  /// The key (or password) that seals the sync snapshots.
  static const syncKey = 'syncKey';

  /// The session of this install on the home server.
  static const casaToken = 'casaToken';

  /// The token of this device on the sync server.
  static const syncToken = 'syncToken';

  /// Cloudflare Access service token of this device (optional).
  static const accessId = 'accessId';
  static const accessSecret = 'accessSecret';

  /// The Dinzo API key, when the app calls the Dinzo itself.
  static const dinzoKey = 'dinzoKey';

  /// Where each one lived before ([migrateFromPreferences]).
  static const _legacy = {
    syncKey: 'hybridSyncPassword',
    dinzoKey: PreferencesKeys.dinzoApiKey,
  };

  static const _storage = FlutterSecureStorage();

  /// In the browser, how long a login lasts: then the token and the keys go
  /// and the data stays ([sessionEnded]).
  static const sessionLength = Duration(days: 30);

  /// When the browser's login was made (in the vault, with the secrets).
  static const _sessionStartKey = 'sessaoDesde';

  /// The browser's login ran out at this start: the screens ask for it again.
  static bool sessionEnded = false;

  /// For tests of the session's end.
  static DateTime Function() clock = DateTime.now;
  static final Map<String, String> _cache = {};

  /// False when the vault could not be read or written: the old places stay
  /// in use and the sync server cannot be turned on.
  static bool available = true;

  /// The demo's own secrets, in memory only: the demo never reads nor
  /// writes the real vault (it is shown to other people).
  static final Map<String, String> _demo = {};

  static Future<void> load() async {
    if (DemoMode.active) {
      _demo.clear();
      return;
    }
    try {
      _cache
        ..clear()
        ..addAll(await _storage.readAll());
      available = true;
      sessionEnded = false;
      if (AppPlatform.isWeb) {
        final started = int.tryParse(_cache[_sessionStartKey] ?? '');
        final age = started == null
            ? null
            : clock().difference(DateTime.fromMillisecondsSinceEpoch(started));
        if (age != null && age > sessionLength) {
          await _storage.deleteAll();
          _cache.clear();
          sessionEnded = true;
          _logger.info('The browser login ran out: token and keys removed');
        }
      }
    } catch (e, st) {
      available = false;
      _logger.handle(e, st, 'The system vault could not be read');
    }
  }

  /// The value, from the vault, else from where it lived before migrating.
  static String? cached(String name) {
    if (DemoMode.active) return _demo[name];
    // The browser never keeps the Dinzo key, nor reads the old places.
    if (AppPlatform.isWeb) return name == dinzoKey ? null : _cache[name];
    final value = _cache[name];
    if (value != null && value.isNotEmpty) return value;
    final legacy = _legacy[name];
    if (legacy == null) return null;
    final old = ServiceConfig.sharedPreferences?.getString(legacy);
    return old == null || old.isEmpty ? null : old;
  }

  static Future<String?> read(String name) async => cached(name);

  /// Stores [value] (null removes it) in the vault and takes it out of its
  /// old place. Throws [StateError] when the vault is not available.
  static Future<void> write(String name, String? value) async {
    if (DemoMode.active) {
      if (value == null || value.isEmpty) {
        _demo.remove(name);
      } else {
        _demo[name] = value;
      }
      return;
    }
    if (!available) throw StateError('Sem cofre de senhas no sistema');
    if (AppPlatform.isWeb && name == dinzoKey) return;
    try {
      if (AppPlatform.isWeb && value != null && value.isNotEmpty) {
        // Each login in the browser counts its 30 days from now.
        final now = '${clock().millisecondsSinceEpoch}';
        await _storage.write(key: _sessionStartKey, value: now);
        _cache[_sessionStartKey] = now;
      }
      if (value == null || value.isEmpty) {
        await _storage.delete(key: name);
        _cache.remove(name);
      } else {
        await _storage.write(key: name, value: value);
        _cache[name] = value;
      }
    } catch (e, st) {
      available = false;
      _logger.handle(e, st, 'The system vault could not be written');
      throw StateError('Sem cofre de senhas no sistema');
    }
    final legacy = _legacy[name];
    if (legacy != null) await ServiceConfig.sharedPreferences?.remove(legacy);
  }

  /// Everything in the vault goes (the browser's way out).
  static Future<void> clearAll() async {
    if (DemoMode.active) {
      _demo.clear();
      return;
    }
    try {
      await _storage.deleteAll();
    } catch (e, st) {
      _logger.handle(e, st, 'The system vault could not be cleared');
    }
    _cache.clear();
  }

  /// Moves the secrets that lived in the preferences into the vault. Kept
  /// where they were if the vault fails, so nothing stops working.
  static Future<void> migrateFromPreferences() async {
    if (!available || DemoMode.active) return;
    for (final MapEntry(key: name, value: legacy) in _legacy.entries) {
      final old = ServiceConfig.sharedPreferences?.getString(legacy);
      if (old == null || old.isEmpty) continue;
      if (_cache[name] != null && _cache[name]!.isNotEmpty) {
        await ServiceConfig.sharedPreferences?.remove(legacy);
        continue;
      }
      try {
        await write(name, old);
      } on StateError {
        return;
      }
    }
  }
}
