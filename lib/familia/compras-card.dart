import 'package:flutter/material.dart';

import 'compras-sheet.dart';
import 'familia-api.dart';
import 'familia-secao.dart';

export 'compras-sheet.dart' show abrirCompras;

/// The shopping list on the Início: the first open items (the server sends
/// at most 5), "e mais N", "+" to add; the title opens the whole list.
class ComprasCard extends StatelessWidget {
  const ComprasCard({
    super.key,
    required this.itens,
    required this.abertas,
    required this.onChanged,
  });

  final List<ItemCompra> itens;
  final int abertas;
  final VoidCallback onChanged;

  Future<void> _abrir(BuildContext context) async {
    await abrirCompras(context);
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mais = abertas - itens.length;
    return FamiliaSecao(
      titulo: 'Compras',
      onTitulo: () => _abrir(context),
      acoes: [
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Adicionar',
          icon: const Icon(Icons.add),
          onPressed: () async {
            await adicionarCompras(context);
            onChanged();
          },
        ),
      ],
      child: itens.isEmpty
          ? null
          : Card(
              margin: EdgeInsets.zero,
              child: Column(
                children: [
                  for (final i in itens)
                    CheckboxListTile(
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: false,
                      title: Text(i.nome),
                      onChanged: (_) async {
                        if (await mudarNoServidor(
                          context,
                          () => FamiliaApi.marcarCompra(i.id, true),
                        )) {
                          onChanged();
                        }
                      },
                    ),
                  if (mais > 0)
                    ListTile(
                      dense: true,
                      title: Text(
                        'e mais $mais',
                        style: TextStyle(color: theme.colorScheme.primary),
                      ),
                      onTap: () => _abrir(context),
                    ),
                ],
              ),
            ),
    );
  }
}
