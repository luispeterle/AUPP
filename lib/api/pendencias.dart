import 'dart:async';

import 'package:aupp/api/api-client.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/logger.dart';
import 'package:flutter/foundation.dart';

/// [ruleRemove]: edited here, and an app rule takes it out of the Extrato.
enum PendenciaKind { conflict, ruleRemove, noCategory }

/// One side of a pendência: what the Dinzo says, or what is here.
class PendenciaSide {
  final String title;
  final double? value;
  final String? date;
  final String? category;

  const PendenciaSide(this.title, this.value, this.date, this.category);

  static PendenciaSide? from(Object? json) => json is Map
      ? PendenciaSide(
          json['titulo'] as String? ?? '',
          (json['valor'] as num?)?.toDouble(),
          json['data'] as String?,
          json['categoria'] as String?,
        )
      : null;
}

/// What the home server's Dinzo sync left for the person to decide
/// (`server/api/src/pendencias.rs`).
class Pendencia {
  final String key;
  final PendenciaKind kind;
  final PendenciaSide? dinzo;
  final PendenciaSide? here;

  /// Why an app rule takes it out ([PendenciaKind.ruleRemove]).
  final String? reason;

  const Pendencia(this.key, this.kind, this.dinzo, this.here, [this.reason]);

  factory Pendencia.fromJson(Map json) => Pendencia(
    json['chave'] as String,
    switch (json['tipo']) {
      'conflito' => PendenciaKind.conflict,
      'tirar' => PendenciaKind.ruleRemove,
      _ => PendenciaKind.noCategory,
    },
    PendenciaSide.from(json['dinzo']),
    PendenciaSide.from(json['aqui']),
    json['motivo'] as String?,
  );
}

/// The pendências of the space on screen, kept up to date by the server's
/// "changed" notices.
class Pendencias {
  Pendencias._();

  static final _logger = Logger.withClass(Pendencias);

  static final items = ValueNotifier<List<Pendencia>>(const []);
  static StreamSubscription<ApiChange>? _listening;

  /// Loads now and again whenever the space's preferences change.
  static void start() {
    _listening ??= ApiClient.changes.listen((change) {
      if (change.space == '*' ||
          (change.space == Spaces.active &&
              change.tables.contains('space_prefs'))) {
        unawaited(load());
      }
    });
    unawaited(load());
  }

  static Future<void> load([String? space]) async {
    final client = ApiClient.instance;
    if (client == null) return;
    try {
      final list = await client.call(
        space ?? Spaces.active,
        'pendencias.listar',
        const {},
      );
      items.value = [
        for (final p in (list as List? ?? const []))
          if (p is Map) Pendencia.fromJson(p),
      ];
    } catch (e) {
      _logger.warning('Pendências: $e');
    }
  }

  /// [choice]: `aceitar`, `manter`, `apagar` or `categoria:<nome>`. One
  /// already decided (on another device) just goes.
  static Future<void> resolve(String space, String key, String choice) async {
    items.value = [
      for (final p in items.value)
        if (p.key != key) p,
    ];
    try {
      await ApiClient.instance!.call(space, 'pendencias.resolver', {
        'chave': key,
        'escolha': choice,
      });
    } on ApiError catch (e) {
      if (e.message != 'ja_resolvida') rethrow;
    }
  }
}
