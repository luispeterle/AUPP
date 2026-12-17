import 'package:flutter/material.dart';

import 'familia-api.dart';
import 'familia-secao.dart';

/// From 1 (sad) to 5 (happy).
const carinhas = ['😞', '🙁', '😐', '🙂', '😄'];

/// Today's mood: the 5 faces to pick mine (tapping the picked one writes a
/// line), and today's of each other person of the family.
class HumorCard extends StatelessWidget {
  const HumorCard({super.key, required this.humor, required this.onChanged});

  final List<Humor> humor;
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
        title: Text(carinhas[meu.carinha - 1]),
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
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (var i = 1; i <= carinhas.length; i++)
                    InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => meu?.carinha == i
                          ? _nota(context, meu!)
                          : _definir(context, i, meu?.nota),
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: meu?.carinha == i
                              ? theme.colorScheme.primaryContainer
                              : null,
                        ),
                        child: Text(
                          carinhas[i - 1],
                          style: TextStyle(
                            fontSize: 26,
                            color: meu == null || meu.carinha == i
                                ? null
                                : Colors.black.withValues(alpha: 0.35),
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
                  leading: Text(
                    carinhas[h.carinha - 1],
                    style: const TextStyle(fontSize: 22),
                  ),
                  title: Text(h.nome),
                  subtitle: h.nota == null ? null : Text(h.nota!),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
