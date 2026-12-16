import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';

import 'spaces.dart';

/// Preferences that are the person's own, kept in her database
/// (`space_prefs`) so they go wherever her data goes and never mix with
/// someone else's: the lots typed by hand, the Extrato's wallets, the paper
/// money wallet and the budget plan. Read without waiting from a cache of
/// each space ([load]); the home space falls back to where they lived
/// before (the preferences) while its database has no row yet.
class SpacePrefs {
  SpacePrefs._();

  static final _logger = Logger.withClass(SpacePrefs);

  static const keys = {
    PreferencesKeys.assetLots,
    PreferencesKeys.totalWallets,
    PreferencesKeys.cashWallet,
    PreferencesKeys.budgetPlan,
    'outrosCartoes',
  };

  /// The lists among [keys], stored as JSON.
  static const _lists = {PreferencesKeys.totalWallets};

  /// The values of each open database ([load]), by the database itself: a
  /// database opened anew (another space, a replaced file) starts empty.
  static final Expando<Map<String, String?>> _cache = Expando();

  /// Reads the current space's values (on start, after a space switch or
  /// arriving data).
  static Future<void> load() async {
    try {
      final db = await SqliteDatabase.instance.database;
      if (db == null) return;
      _cache[db] = {
        for (final row in await db.query('space_prefs'))
          row['key'] as String: row['value'] as String?,
      };
    } catch (e, st) {
      _logger.handle(e, st, 'Could not read the space preferences');
    }
  }

  static bool get _onHome => Spaces.current == Spaces.home;

  static String? _fromPreferences(String key) {
    final prefs = ServiceConfig.sharedPreferences;
    if (_lists.contains(key)) {
      final list = prefs?.getStringList(key);
      return list == null ? null : jsonEncode(list);
    }
    return prefs?.getString(key);
  }

  static String? _raw(String key) {
    final db = SqliteDatabase.openHandle;
    final values = db == null ? null : _cache[db];
    if (values != null && values.containsKey(key)) return values[key];
    return _onHome ? _fromPreferences(key) : null;
  }

  static String? getString(String key) => _raw(key);

  static List<String>? getStringList(String key) {
    final raw = _raw(key);
    if (raw == null) return null;
    try {
      return (jsonDecode(raw) as List).cast<String>();
    } catch (_) {
      return null;
    }
  }

  /// Stores [value] (null clears it, and stays cleared) in the current
  /// space's database; it goes to the other devices with it. With no
  /// database open (a test of a screen alone), where it lived before.
  static Future<void> setString(String key, String? value) async {
    final db = SqliteDatabase.openHandle;
    if (db == null) {
      final prefs = ServiceConfig.sharedPreferences;
      if (value == null) {
        await prefs?.remove(key);
      } else if (_lists.contains(key)) {
        await prefs?.setStringList(
          key,
          (jsonDecode(value) as List).cast<String>(),
        );
      } else {
        await prefs?.setString(key, value);
      }
      return;
    }
    (_cache[db] ??= {})[key] = value;
    await db.insert('space_prefs', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    SqliteDatabase.notifyChanged();
  }

  static Future<void> setStringList(String key, List<String>? value) =>
      setString(key, value == null ? null : jsonEncode(value));

  /// The current space's values, for the JSON backup.
  static Map<String, Object> export() => {
    for (final key in keys)
      if (_lists.contains(key) ? getStringList(key) != null : getString(key) != null)
        key: _lists.contains(key) ? getStringList(key)! : getString(key)!,
  };

  /// The space's values from where they lived before (the preferences),
  /// moved into its database (schema 39). Removed from the preferences.
  static Future<void> moveFromPreferences(DatabaseExecutor db) async {
    final prefs = ServiceConfig.sharedPreferences;
    if (prefs == null) return;
    for (final key in keys) {
      final String? value;
      if (_lists.contains(key)) {
        final list = prefs.getStringList(key);
        value = list == null ? null : jsonEncode(list);
      } else {
        value = prefs.getString(key);
      }
      if (value == null) continue;
      await db.insert('space_prefs', {
        'key': key,
        'value': value,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await prefs.remove(key);
    }
  }
}
