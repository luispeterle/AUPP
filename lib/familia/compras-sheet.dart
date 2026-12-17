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

  Future<bool> _adicionar() async {
    final nome = _campo.text.trim();
    if (nome.isEmpty) return true;
    final ok = await mudarNoServidor(
      context,
      () => FamiliaApi.adicionarCompra(nome),
    );
    // What was typed meanwhile, with the keyboard still open, stays.
    if (ok && _campo.text.trim() == nome) _campo.clear();
    return ok;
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
      onSubmitted: (_) async {
        await _adicionar();
        _foco.requestFocus();
      },
    ),
    actions: [
      TextButton(
        // What is still typed goes in too.
        onPressed: () async {
          if (await _adicionar() && context.mounted) Navigator.pop(context);
        },
        child: const Text('Pronto'),
      ),
    ],
  );
}

/// The lists in a bottom sheet: a tab per list (the Mercado first, "Nova
/// lista" last; holding a tab renames or deletes it), add on top, the open
/// items, then the bought ones struck through; swipe deletes, holding an
/// item moves it to another list.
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
  String _lista = FamiliaApi.mercado;
  Compras? _compras;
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
      var compras = await FamiliaApi.listarCompras(lista: _lista);
      // Deleted on another device: back to the Mercado.
      if (!compras.listas.any((l) => l.id == _lista)) {
        _lista = FamiliaApi.mercado;
        compras = await FamiliaApi.listarCompras();
      }
      if (mounted) setState(() => _compras = compras);
    } catch (_) {
      if (mounted) {
        setState(() => _compras ??= const Compras(itens: [], listas: []));
      }
    }
  }

  Future<void> _abrir(String lista) async {
    setState(() => _lista = lista);
    await _carregar();
  }

  Future<void> _mudar(Future<void> Function() mudar) async {
    if (await mudarNoServidor(context, mudar)) await _carregar();
  }

  Future<void> _adicionar() async {
    final nome = _campo.text.trim();
    if (nome.isEmpty) return;
    _campo.clear();
    final lista = _lista;
    await _mudar(() => FamiliaApi.adicionarCompra(nome, lista: lista));
  }

  Future<bool> _confirmar(String titulo, String texto, String acao) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(titulo),
          content: Text(texto),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(acao),
            ),
          ],
        ),
      ) ==
      true;

  static String _saem(int n) => n == 1 ? 'Sai 1 item' : 'Saem $n itens';

  Future<void> _limpar() async {
    final n = (_compras?.itens ?? const []).where((i) => i.comprado).length;
    if (!await _confirmar(
      'Limpar comprados?',
      '${_saem(n)} da lista.',
      'Limpar',
    )) {
      return;
    }
    final lista = _lista;
    await _mudar(() => FamiliaApi.limparComprados(lista: lista));
  }

  /// Asks a list's name: [atual] to rename, else a new one.
  Future<String?> _nome({String? atual, bool podeApagar = false}) =>
      showDialog<String>(
        context: context,
        builder: (_) => _NomeDaLista(atual: atual, podeApagar: podeApagar),
      );

  Future<void> _novaLista() async {
    final nome = (await _nome())?.trim();
    if (nome == null || nome.isEmpty || !mounted) return;
    String? id;
    if (await mudarNoServidor(
      context,
      () async => id = await FamiliaApi.novaLista(nome),
    )) {
      await _abrir(id!);
    }
  }

  /// Holding a tab: rename it, or delete it with its items (never the
  /// Mercado).
  Future<void> _editarLista(ListaCompras l) async {
    final nome = await _nome(
      atual: l.nome,
      podeApagar: l.id != FamiliaApi.mercado,
    );
    if (nome == null || !mounted) return;
    if (nome == _NomeDaLista.apagar) {
      final itens = await FamiliaApi.listarCompras(lista: l.id)
          .then((c) => c.itens.length)
          .catchError((_) => 0);
      if (!mounted ||
          !await _confirmar(
            'Apagar ${l.nome}?',
            itens == 0 ? 'A lista está vazia.' : '${_saem(itens)} junto.',
            'Apagar',
          )) {
        return;
      }
      await _mudar(() => FamiliaApi.apagarLista(l.id));
      return;
    }
    final novo = nome.trim();
    if (novo.isEmpty || novo == l.nome) return;
    await _mudar(() => FamiliaApi.renomearLista(l.id, novo));
  }

  /// Holding an item: to which other list.
  Future<void> _mover(ItemCompra item) async {
    final outras = [
      for (final l in _compras?.listas ?? const <ListaCompras>[])
        if (l.id != _lista) l,
    ];
    if (outras.isEmpty) return;
    final para = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                'Mover "${item.nome}" para',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            for (final l in outras)
              ListTile(
                leading: const Icon(Icons.drive_file_move_outline),
                title: Text(l.nome),
                onTap: () => Navigator.pop(context, l.id),
              ),
          ],
        ),
      ),
    );
    if (para == null) return;
    await _mudar(() => FamiliaApi.moverCompra(item.id, para));
  }

  Widget _abas() {
    final listas = _compras?.listas ?? const <ListaCompras>[];
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (final l in listas)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: GestureDetector(
                onLongPress: () => _editarLista(l),
                child: ChoiceChip(
                  label: Text(
                    l.abertos == 0 ? l.nome : '${l.nome} · ${l.abertos}',
                  ),
                  selected: l.id == _lista,
                  showCheckmark: false,
                  onSelected: (_) => _abrir(l.id),
                ),
              ),
            ),
          ActionChip(
            avatar: const Icon(Icons.add, size: 18),
            label: const Text('Nova lista'),
            onPressed: _novaLista,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final itens = _compras?.itens ?? const <ItemCompra>[];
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
                    onPressed: itens.any((i) => i.comprado) ? _limpar : null,
                  ),
                ],
              ),
            ),
            _abas(),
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
                        setState(
                          () => _compras = Compras(
                            itens: [...itens]..remove(i),
                            listas: _compras!.listas,
                          ),
                        );
                        _mudar(() => FamiliaApi.apagarCompra(i.id));
                      },
                      child: CompraLinha(
                        item: i,
                        onMarcar: (v) =>
                            _mudar(() => FamiliaApi.marcarCompra(i.id, v)),
                        onSegurar: () => _mover(i),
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

/// A list's name: new ("Criar") or to rename ("Salvar", and "Apagar" when
/// [podeApagar], answered as [apagar]).
class _NomeDaLista extends StatefulWidget {
  const _NomeDaLista({this.atual, this.podeApagar = false});

  static const apagar = '\u0000apagar';

  final String? atual;
  final bool podeApagar;

  @override
  State<_NomeDaLista> createState() => _NomeDaListaState();
}

class _NomeDaListaState extends State<_NomeDaLista> {
  late final _campo = TextEditingController(text: widget.atual);

  @override
  void dispose() {
    _campo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.atual == null ? 'Nova lista' : 'Lista'),
    content: TextField(
      controller: _campo,
      autofocus: true,
      textCapitalization: TextCapitalization.sentences,
      decoration: const InputDecoration(hintText: 'Nome'),
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      if (widget.podeApagar)
        TextButton(
          onPressed: () => Navigator.pop(context, _NomeDaLista.apagar),
          child: const Text('Apagar'),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _campo.text),
        child: Text(widget.atual == null ? 'Criar' : 'Salvar'),
      ),
    ],
  );
}

/// One item: only the box marks it, with a target wider than the box but
/// never the whole row.
class CompraLinha extends StatelessWidget {
  const CompraLinha({
    super.key,
    required this.item,
    required this.onMarcar,
    this.onSegurar,
  });

  final ItemCompra item;
  final ValueChanged<bool> onMarcar;

  /// Holding the name (the box only marks).
  final VoidCallback? onSegurar;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        InkResponse(
          key: ValueKey('marcar ${item.nome}'),
          radius: 28,
          onTap: () => onMarcar(!item.comprado),
          child: SizedBox(
            width: 56,
            height: 48,
            child: Center(
              child: Checkbox(
                value: item.comprado,
                onChanged: (v) => onMarcar(v!),
              ),
            ),
          ),
        ),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: onSegurar,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, 12, 16, 12),
              child: Text(
                item.nome,
                style: item.comprado
                    ? TextStyle(
                        decoration: TextDecoration.lineThrough,
                        color: theme.disabledColor,
                      )
                    : null,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
