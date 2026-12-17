import 'package:flutter/material.dart';

import 'familia-api.dart';
import 'familia-secao.dart';

/// Today's mood: the server's moods to pick mine (tapping the picked one
/// writes a line), and today's of each other person of the family.
class HumorCard extends StatelessWidget {
  const HumorCard({
    super.key,
    required this.humor,
    required this.opcoes,
    required this.onChanged,
  });

  final List<Humor> humor;
  final List<OpcaoHumor> opcoes;
  final VoidCallback onChanged;

  Future<void> _definir(BuildContext context, int carinha, String? nota) async {
    if (await mudarNoServidor(
      context,
      () => FamiliaApi.definirHumor(carinha, nota),
    )) {
      onChanged();
    }
  }

  Future<void> _nota(BuildContext context, Humor meu) async {
    final campo = TextEditingController(text: meu.nota);
    final nota = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${meu.emoji} ${meu.como}'),
        content: TextField(
          controller: campo,
          autofocus: true,
          maxLength: 140,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Como foi o dia?'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, campo.text),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    campo.dispose();
    if (nota != null && context.mounted) {
      await _definir(context, meu.carinha, nota);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final meu = humor.where((h) => h.meu).firstOrNull;
    final outros = humor.where((h) => !h.meu);
    return FamiliaSecao(
      titulo: 'Humor',
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  for (final o in opcoes)
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => meu?.carinha == o.carinha
                            ? _nota(context, meu!)
                            : _definir(context, o.carinha, meu?.nota),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            color: meu?.carinha == o.carinha
                                ? theme.colorScheme.primaryContainer
                                : null,
                          ),
                          child: Opacity(
                            opacity: meu == null || meu.carinha == o.carinha
                                ? 1
                                : 0.4,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  o.emoji,
                                  style: const TextStyle(fontSize: 26),
                                ),
                                Text(
                                  o.nome,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              if (meu?.nota != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                  child: Text(
                    meu!.nota!,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              for (final h in outros)
                ListTile(
                  dense: true,
                  leading: Text(h.emoji, style: const TextStyle(fontSize: 22)),
                  title: Text(
                    h.como.isEmpty ? h.nome : '${h.nome} · ${h.como}',
                  ),
                  subtitle: h.nota == null ? null : Text(h.nota!),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
