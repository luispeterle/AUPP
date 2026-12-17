import 'dart:async';

import 'package:flutter/material.dart';

import 'familia-api.dart';
import 'familia-secao.dart';

/// A dialog to add items: enter adds and clears the field for the next one.
Future<void> adicionarCompras(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => const _Adicionar(),
);

class _Adicionar extends StatefulWidget {
  const _Adicionar();

  @override
  State<_Adicionar> createState() => _AdicionarState();
}

class _AdicionarState extends State<_Adicionar> {
  final _campo = TextEditingController();
  final _foco = FocusNode();

  @override
  void dispose() {
    _campo.dispose();
    _foco.dispose();
    super.dispose();
  }

  Future<void> _adicionar() async {
    final nome = _campo.text.trim();
    if (nome.isNotEmpty &&
        await mudarNoServidor(
          context,
          () => FamiliaApi.adicionarCompra(nome),
        )) {
      _campo.clear();
    }
    _foco.requestFocus();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Compras'),
    content: TextField(
      controller: _campo,
      focusNode: _foco,
      autofocus: true,
      textCapitalization: TextCapitalization.sentences,
      textInputAction: TextInputAction.done,
      decoration: const InputDecoration(hintText: 'Item'),
      onSubmitted: (_) => _adicionar(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Pronto'),
      ),
    ],
  );
}

/// The whole list in a bottom sheet: add on top, the open items, then the
/// bought ones struck through; swipe deletes.
Future<void> abrirCompras(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) => const _Lista(),
);

class _Lista extends StatefulWidget {
  const _Lista();

  @override
  State<_Lista> createState() => _ListaState();
}

class _ListaState extends State<_Lista> {
  final _campo = TextEditingController();
  List<ItemCompra>? _itens;
  StreamSubscription<void>? _mudou;

  @override
  void initState() {
    super.initState();
    _mudou = FamiliaApi.mudou.listen((_) => _carregar());
    _carregar();
  }

  @override
  void dispose() {
    _mudou?.cancel();
    _campo.dispose();
    super.dispose();
  }

  Future<void> _carregar() async {
    try {
      final itens = await FamiliaApi.listarCompras();
      if (mounted) setState(() => _itens = itens);
    } catch (_) {
      if (mounted) setState(() => _itens ??= const []);
    }
  }

  Future<void> _mudar(Future<void> Function() mudar) async {
    if (await mudarNoServidor(context, mudar)) await _carregar();
  }

  Future<void> _adicionar() async {
    final nome = _campo.text.trim();
    if (nome.isEmpty) return;
    _campo.clear();
    await _mudar(() => FamiliaApi.adicionarCompra(nome));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final itens = _itens ?? const <ItemCompra>[];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Compras', style: theme.textTheme.titleMedium),
                  ),
                  IconButton(
                    tooltip: 'Limpar comprados',
                    icon: const Icon(Icons.remove_done),
                    onPressed: itens.any((i) => i.comprado)
                        ? () => _mudar(FamiliaApi.limparComprados)
                        : null,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _campo,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  hintText: 'Adicionar item',
                  prefixIcon: Icon(Icons.add),
                ),
                onSubmitted: (_) => _adicionar(),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final i in itens)
                    Dismissible(
                      key: ValueKey(i.id),
                      direction: DismissDirection.endToStart,
                      background: Container(
                        color: theme.colorScheme.errorContainer,
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 16),
                        child: const Icon(Icons.delete_outline),
                      ),
                      onDismissed: (_) {
                        setState(() => _itens = [...itens]..remove(i));
                        _mudar(() => FamiliaApi.apagarCompra(i.id));
                      },
                      child: CheckboxListTile(
                        dense: true,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: i.comprado,
                        title: Text(
                          i.nome,
                          style: i.comprado
                              ? TextStyle(
                                  decoration: TextDecoration.lineThrough,
                                  color: theme.disabledColor,
                                )
                              : null,
                        ),
                        onChanged: (v) =>
                            _mudar(() => FamiliaApi.marcarCompra(i.id, v!)),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
