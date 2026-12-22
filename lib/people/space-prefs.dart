import 'package:aupp/api/api-client.dart';
import 'package:aupp/api/api-sql.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:sqflite/sqflite.dart';
import 'package:aupp/services/database/data-changes.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';

import 'spaces.dart';

/// Preferences that are the person's own, kept in her space (`space_prefs`)
/// so they never mix with someone else's: the lots typed by hand, the
/// Extrato's wallets, the paper money wallet and the budget plan. Read
/// without waiting from a cache of each space ([load]).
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

  /// The values of each space ([load]), by its database.
  static Expando<Map<String, String?>> _cache = Expando();

  /// The home server's "changed" notices, heard once.
  static StreamSubscription<ApiChange>? _changes;

  /// Reads the values of every space of this install and of [Spaces.global]
  /// (on start, after a space switch); a write anywhere (another device
  /// too) that touches them reads that space again.
  static Future<void> load() async {
    _changes ??= ApiClient.changes.listen((change) async {
      if (change.space == '*') {
        for (final space in [...Spaces.here, Spaces.global]) {
          await fill(ApiSql.forSpace(space));
        }
      } else if (change.tables.contains('space_prefs')) {
        await fill(ApiSql.forSpace(change.space));
      }
    });
    for (final space in {Spaces.global, Spaces.current, ...Spaces.here}) {
      await fill(ApiSql.forSpace(space));
    }
  }

  /// Reads [db]'s values into the cache.
  static Future<void> fill(Database db) async {
    try {
      _cache[db] = {
        for (final row in await db.query('space_prefs'))
          row['key'] as String: row['value'] as String?,
      };
    } catch (e, st) {
      _logger.handle(e, st, 'Could not read the space preferences');
    }
  }

  /// Tests without the server: the values live only here. Every space
  /// starts with [values] (lists as JSON).
  @visibleForTesting
  static void inMemoryForTesting([Map<String, Object?> values = const {}]) {
    inMemory = true;
    _cache = Expando();
    for (final space in {Spaces.current, Spaces.home, Spaces.global}) {
      _cache[ApiSql.forSpace(space)] = {
        for (final e in values.entries)
          e.key: e.value is List ? jsonEncode(e.value) : e.value?.toString(),
      };
    }
  }

  @visibleForTesting
  static bool inMemory = false;

  static String? getString(String key) => _cache[ApiSql.current]?[key];

  static List<String>? getStringList(String key) {
    final raw = getString(key);
    if (raw == null) return null;
    try {
      return (jsonDecode(raw) as List).cast<String>();
    } catch (_) {
      return null;
    }
  }

  /// Stores [value] (null clears it, and stays cleared) in the current
  /// space.
  static Future<void> setString(String key, String? value) async {
    // Only to look at (together, another person's): nothing changes there.
    if (Spaces.viewOnly) return;
    final db = ApiSql.current;
    (_cache[db] ??= {})[key] = value;
    if (inMemory) return;
    await db.insert('space_prefs', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    DataChanges.notify();
  }

  static Future<void> setStringList(String key, List<String>? value) =>
      setString(key, value == null ? null : jsonEncode(value));
}
