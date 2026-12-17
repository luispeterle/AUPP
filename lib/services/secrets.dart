import 'package:aupp/services/app-platform.dart';
import 'package:aupp/services/logger.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Secrets in the system's vault (Android Keystore, libsecret on Linux), not
/// in the preferences file, which is plain text on disk. Loaded once at
/// start ([load]) so they can be read without waiting ([cached]). Never in
/// backups, logs or the change log.
class Secrets {
  Secrets._();

  static final _logger = Logger.withClass(Secrets);

  /// The session of this install on the AUPP API.
  static const apiToken = 'apiToken';

  /// The session on the Worker (the statement while the AUPP API is off).
  static const workerToken = 'workerToken';

  /// The Dinzo API key, when the app calls the Dinzo itself.
  static const dinzoKey = 'dinzoKey';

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

  /// False when the vault could not be read or written.
  static bool available = true;

  static Future<void> load() async {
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

  /// The value in the vault.
  static String? cached(String name) {
    // The browser never keeps the Dinzo key.
    if (AppPlatform.isWeb && name == dinzoKey) return null;
    final value = _cache[name];
    return value == null || value.isEmpty ? null : value;
  }

  static Future<String?> read(String name) async => cached(name);

  /// Stores [value] (null removes it) in the vault. Throws [StateError] when the vault is not available.
  static Future<void> write(String name, String? value) async {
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
  }

  /// Everything in the vault goes (the browser's way out).
  static Future<void> clearAll() async {
    try {
      await _storage.deleteAll();
    } catch (e, st) {
      _logger.handle(e, st, 'The system vault could not be cleared');
    }
    _cache.clear();
  }
}
