import 'package:flutter/material.dart';

import 'familia-api.dart';
import 'familia-secao.dart';

/// Today's mood: the server's moods to pick mine (tapping the picked one
/// writes a line), and today's of each other person of the family. Only the
/// faces show: the mood's name is for the server.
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

  /// Each face's width.
  static const _carinha = 48.0;

  /// The least room for my line beside the faces; with less, it goes under
  /// them.
  static const _frase = 120.0;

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
        title: Text(meu.emoji),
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

  /// One face; [largura] fixed beside my line, else the faces share the row.
  Widget _botao(
    BuildContext context,
    OpcaoHumor o,
    Humor? meu, {
    double? largura,
  }) {
    final escolhida = meu?.carinha == o.carinha;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => escolhida
          ? _nota(context, meu!)
          : _definir(context, o.carinha, meu?.nota),
      child: Container(
        width: largura,
        padding: const EdgeInsets.symmetric(vertical: 6),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: escolhida
              ? Theme.of(context).colorScheme.primaryContainer
              : null,
        ),
        child: Opacity(
          opacity: meu == null || escolhida ? 1 : 0.4,
          child: Text(o.emoji, style: const TextStyle(fontSize: 26)),
        ),
      ),
    );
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
              LayoutBuilder(
                builder: (context, c) {
                  final nota = meu?.nota;
                  final juntas = Row(
                    children: [
                      for (final o in opcoes)
                        Expanded(child: _botao(context, o, meu)),
                    ],
                  );
                  if (nota == null) return juntas;
                  final frase = Text(
                    nota,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  );
                  if (c.maxWidth >= opcoes.length * _carinha + _frase) {
                    return Row(
                      children: [
                        for (final o in opcoes)
                          _botao(context, o, meu, largura: _carinha),
                        const SizedBox(width: 8),
                        Expanded(child: frase),
                      ],
                    );
                  }
                  return Column(
                    children: [
                      juntas,
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                        child: frase,
                      ),
                    ],
                  );
                },
              ),
              for (final h in outros)
                ListTile(
                  dense: true,
                  leading: Text(h.emoji, style: const TextStyle(fontSize: 22)),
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
