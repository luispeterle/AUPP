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

  /// The least room left on the other person's row for my line; with
  /// less, it goes under my faces.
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

  Widget _botao(BuildContext context, OpcaoHumor o, Humor? meu) {
    final escolhida = meu?.carinha == o.carinha;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => escolhida
          ? _nota(context, meu!)
          : _definir(context, o.carinha, meu?.nota),
      child: Container(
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

  static const _emoji = TextStyle(fontSize: 22);

  /// How wide [texto] is in one line.
  static double _largura(BuildContext context, String texto, TextStyle? s) =>
      (TextPainter(
        text: TextSpan(text: texto, style: s),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout()).width;

  /// The other person's row: face, name and line, and [minha] at the far
  /// right when given.
  Widget _dela(BuildContext context, Humor h, Text? minha) {
    final theme = Theme.of(context);
    final texto = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(h.nome, style: theme.textTheme.bodyMedium),
        if (h.nota != null) Text(h.nota!, style: theme.textTheme.bodySmall),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: [
          Text(h.emoji, style: _emoji),
          const SizedBox(width: 12),
          if (minha == null)
            Expanded(child: texto)
          else ...[
            texto,
            const SizedBox(width: 12),
            Expanded(child: minha),
          ],
        ],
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
                  final primeira = outros.firstOrNull;
                  // Beside the first other person when her text leaves room.
                  var aoLado = false;
                  if (nota != null && primeira != null) {
                    final dela = [
                      _largura(
                        context,
                        primeira.nome,
                        theme.textTheme.bodyMedium,
                      ),
                      if (primeira.nota != null)
                        _largura(
                          context,
                          primeira.nota!,
                          theme.textTheme.bodySmall,
                        ),
                    ].reduce((a, b) => a > b ? a : b);
                    final sobra =
                        c.maxWidth -
                        16 -
                        _largura(context, primeira.emoji, _emoji) -
                        24 -
                        dela;
                    aoLado = sobra >= _frase;
                  }
                  Text frase(TextAlign a) => Text(
                    nota!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: a,
                    style: theme.textTheme.bodySmall,
                  );
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          for (final o in opcoes)
                            Expanded(child: _botao(context, o, meu)),
                        ],
                      ),
                      if (nota != null && !aoLado)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                          child: frase(TextAlign.start),
                        ),
                      for (final h in outros)
                        _dela(
                          context,
                          h,
                          aoLado && h == primeira ? frase(TextAlign.end) : null,
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
