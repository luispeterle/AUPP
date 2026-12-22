import 'package:aupp/services/app-platform.dart';

import 'dart:convert';
import 'dart:io';

import 'package:aupp/services/logger.dart';
import 'package:sqflite/sqflite.dart';

/// One change made by hand, or a sync decision by the user.
class ChangeLogEntry {
  final DateTime at;
  final String device;

  /// "Criou", "Editou", "Excluiu" or "Sincronização".
  final String action;

  /// The table the change was in. Empty for a sync decision.
  final String target;
  final String title;

  /// Only the fields that changed; each side is null when the row did not
  /// exist on it.
  final Map<String, dynamic>? before;
  final Map<String, dynamic>? after;

  const ChangeLogEntry({
    required this.at,
    required this.device,
    required this.action,
    required this.target,
    required this.title,
    this.before,
    this.after,
  });

  factory ChangeLogEntry.fromMap(Map<String, Object?> row) => ChangeLogEntry(
    at: DateTime.fromMillisecondsSinceEpoch(row['at'] as int),
    device: row['device'] as String,
    action: row['action'] as String,
    target: row['target'] as String,
    title: row['title'] as String,
    before: _decode(row['before_values']),
    after: _decode(row['after_values']),
  );

  static Map<String, dynamic>? _decode(Object? text) =>
      text == null ? null : jsonDecode(text as String) as Map<String, dynamic>;
}

/// The changes made by hand, kept by the home server in each space's
/// `change_log` (server/api: historico).
class ChangeLog {
  static final _logger = Logger.withClass(ChangeLog);

  static const table = 'change_log';

  /// How this device is named in the log.
  static String get device => AppPlatform.isWeb
      ? 'Navegador'
      : AppPlatform.isAndroid
      ? 'Celular'
      : 'Computador (${Platform.localHostname})';

  /// Newest first.
  static Future<List<ChangeLogEntry>> read(Database db, {int? limit}) async {
    try {
      final rows = await db.query(table, orderBy: 'id DESC', limit: limit);
      return rows.map(ChangeLogEntry.fromMap).toList();
    } catch (e, st) {
      _logger.handle(e, st, 'Could not read the change log');
      return const [];
    }
  }
}
