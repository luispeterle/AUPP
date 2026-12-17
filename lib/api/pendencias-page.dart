import 'package:aupp/api/pendencias.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// A strip on top of the app while the server waits for a decision.
class PendenciasBanner extends StatelessWidget {
  const PendenciasBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<List<Pendencia>>(
      valueListenable: Pendencias.items,
      builder: (context, items, _) => items.isEmpty
          ? const SizedBox.shrink()
          : Material(
              color: scheme.tertiaryContainer,
              child: SafeArea(
                bottom: false,
                child: InkWell(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const PendenciasPage()),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.rule,
                          size: 18,
                          color: scheme.onTertiaryContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${items.length} esperando você decidir',
                            style: TextStyle(color: scheme.onTertiaryContainer),
                          ),
                        ),
                        Icon(
                          Icons.chevron_right,
                          color: scheme.onTertiaryContainer,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// The Dinzo sync's pendências, each with its choices.
class PendenciasPage extends StatelessWidget {
  const PendenciasPage({super.key});

  static final _money = NumberFormat.simpleCurrency(locale: 'pt_BR');

  String _describe(PendenciaSide? s) => s == null
      ? '—'
      : [
          s.title,
          if (s.value != null) _money.format(s.value),
          s.category ?? 'Sem categoria',
        ].join(' · ');

  Future<void> _choose(BuildContext context, Pendencia p, String choice) async {
    try {
      await Pendencias.resolve(Spaces.active, p.key, choice);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Não deu: $e')));
      }
    }
  }

  Future<void> _pickCategory(BuildContext context, Pendencia p) async {
    final categories =
        (await ServiceConfig.database.getAllCategories()).nonNulls
            .map((c) => c.name)
            .nonNulls
            .toSet()
            .toList()
          ..sort();
    if (!context.mounted) return;
    final name = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => ListView(
        children: [
          for (final c in categories)
            ListTile(title: Text(c), onTap: () => Navigator.pop(context, c)),
        ],
      ),
    );
    if (name != null && context.mounted)
      await _choose(context, p, 'categoria:$name');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Para decidir')),
      body: ValueListenableBuilder<List<Pendencia>>(
        valueListenable: Pendencias.items,
        builder: (context, items, _) => items.isEmpty
            ? const Center(child: Text('Nada esperando você.'))
            : ListView.separated(
                itemCount: items.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  final p = items[i];
                  final (title, actions) = switch (p.kind) {
                    PendenciaKind.conflict => (
                      'Mudou aqui e na Dinzo',
                      [
                        TextButton(
                          onPressed: () => _choose(context, p, 'manter'),
                          child: const Text('Manter o daqui'),
                        ),
                        FilledButton.tonal(
                          onPressed: () => _choose(context, p, 'aceitar'),
                          child: const Text('Usar o da Dinzo'),
                        ),
                      ],
                    ),
                    PendenciaKind.ruleRemove => (
                      'Sai do Extrato: ${p.reason ?? 'regra do app'}',
                      [
                        TextButton(
                          onPressed: () => _choose(context, p, 'manter'),
                          child: const Text('Manter'),
                        ),
                        FilledButton.tonal(
                          onPressed: () => _choose(context, p, 'apagar'),
                          child: const Text('Apagar'),
                        ),
                      ],
                    ),
                    PendenciaKind.noCategory => (
                      'Sem categoria',
                      [
                        FilledButton.tonal(
                          onPressed: () => _pickCategory(context, p),
                          child: const Text('Escolher categoria'),
                        ),
                      ],
                    ),
                  };
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        if (p.dinzo != null)
                          Text('Dinzo: ${_describe(p.dinzo)}'),
                        if (p.here != null) Text('Aqui: ${_describe(p.here)}'),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          spacing: 8,
                          children: actions,
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),
    );
  }
}
