import 'dart:convert';

import 'package:aupp/api/api-client.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/logger.dart';

/// One sync of the history.
class DinzoSyncLogEntry {
  final DateTime at;

  /// "auto" (on app open) or "manual" (sync screen).
  final String trigger;

  /// "rápido" or "completo".
  final String mode;

  /// What happened: "aplicado", "avisos" (applied, with something to look
  /// at), "revisar" (auto sync left it to the user) or "erro".
  final String outcome;
  final String summary;
  final List<String> warnings;

  /// One line per record touched: "+ novo", "~ atualizado", "− removido".
  final List<String> items;

  DinzoSyncLogEntry({
    required this.at,
    required this.trigger,
    required this.mode,
    required this.outcome,
    required this.summary,
    this.warnings = const [],
    this.items = const [],
  });

  Map<String, dynamic> toJson() => {
    'at': at.toIso8601String(),
    'trigger': trigger,
    'mode': mode,
    'outcome': outcome,
    'summary': summary,
    if (warnings.isNotEmpty) 'warnings': warnings,
    if (items.isNotEmpty) 'items': items,
  };

  factory DinzoSyncLogEntry.fromJson(Map<String, dynamic> json) =>
      DinzoSyncLogEntry(
        at: DateTime.parse(json['at'] as String),
        trigger: json['trigger'] as String? ?? '',
        mode: json['mode'] as String? ?? '',
        outcome: json['outcome'] as String? ?? '',
        summary: json['summary'] as String? ?? '',
        warnings: (json['warnings'] as List?)?.cast<String>() ?? const [],
        items: (json['items'] as List?)?.cast<String>() ?? const [],
      );

  /// A row of the home server's `trabalho.registro`.
  factory DinzoSyncLogEntry.fromServer(Map row) {
    List<String> lines(Object? text) => text is String && text.isNotEmpty
        ? (jsonDecode(text) as List).cast<String>()
        : const [];
    return DinzoSyncLogEntry(
      at: DateTime.parse(row['em'] as String),
      trigger: row['gatilho'] as String? ?? '',
      mode: row['modo'] as String? ?? '',
      outcome: row['resultado'] as String? ?? '',
      summary: row['resumo'] as String? ?? '',
      warnings: lines(row['avisos']),
      items: lines(row['itens']),
    );
  }
}

/// The history of the Dinzo syncs: the home server's (`trabalho.registro`).
class DinzoSyncLog {
  static final _logger = Logger.withClass(DinzoSyncLog);

  /// A sync made on this device (an extension's), in the app's log.
  static void add(DinzoSyncLogEntry entry) {
    _logger.info(
      'Sync ${entry.trigger}/${entry.mode} ${entry.outcome}: ${entry.summary}',
    );
    for (final w in entry.warnings) {
      _logger.warning(w);
    }
    for (final item in entry.items) {
      _logger.info(item);
    }
  }

  /// Newest first.
  static Future<List<DinzoSyncLogEntry>> read() async {
    try {
      final rows = await ApiClient.instance!.call(
        Spaces.active,
        'trabalho.registro',
        const {'quantos': 100},
      );
      return [
        for (final r in rows as List? ?? const [])
          if (r is Map) DinzoSyncLogEntry.fromServer(r),
      ];
    } catch (e, st) {
      _logger.handle(e, st, 'Could not read the server sync history');
      return [];
    }
  }

  static Future<String> rawText() async =>
      [for (final e in await read()) jsonEncode(e.toJson())].join('\n');
}
