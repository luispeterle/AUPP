import 'package:aupp/familia/familia-secao.dart';
import 'package:flutter/material.dart';

import 'livros-api.dart';
import 'livros-comum.dart';

/// The Livros card on the Início, under the shopping list: the book being
/// read and a short line of numbers; a tap opens the whole Livros screen.
class LivrosCard extends StatelessWidget {
  const LivrosCard({super.key, required this.dados, this.onTap});

  final CardLivros dados;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final livro = dados.livro;
    final linha = Text(
      dados.linha,
      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
    return FamiliaSecao(
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: livro == null
                ? linha
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Capa(livro: livro, largura: 48),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(livro.titulo, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
                            if (livro.autor.isNotEmpty)
                              Text(
                                livro.autor,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                              ),
                            if (livro.percentual case final p?) ...[
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: LinearProgressIndicator(
                                      value: p.clamp(0.0, 1.0),
                                      minHeight: 5,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(pct(p), style: theme.textTheme.labelSmall),
                                ],
                              ),
                            ],
                            if (dados.faltam case final f?) ...[
                              const SizedBox(height: 4),
                              Text(f, style: theme.textTheme.bodySmall),
                            ],
                            const SizedBox(height: 8),
                            linha,
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
