import 'dart:async';

import 'package:aupp/helpers/amount-input-utils.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'familia-api.dart';
import 'familia-secao.dart';
import 'perfil.dart';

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
/// lista" last; holding a tab and dragging moves it among its group, holding
/// and letting go renames or deletes it), add on top (name and an
/// optional value), the items in their order, the bought ones struck through
/// in place; holding an item and dragging moves it, holding and letting go
/// edits, moves to another list or deletes it. The total of the values sits
/// on the title row. A list that is one person's only carries
/// her mark on the tab; the others see it and change nothing. The own mark
/// on the title row edits the profile.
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
  final _valor = TextEditingController();
  final _foco = FocusNode();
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
    _valor.dispose();
    _foco.dispose();
    super.dispose();
  }

  Future<void> _carregar() async {
    try {
      final pedida = _lista;
      var compras = await FamiliaApi.listarCompras(lista: pedida);
      // Another tab opened meanwhile: its own load shows it.
      if (pedida != _lista) return;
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

  ListaCompras? get _aberta =>
      _compras?.listas.where((l) => l.id == _lista).firstOrNull;

  /// Someone else's list: seen, never changed.
  bool get _travada => _aberta?.travada ?? false;

  Future<void> _adicionar() async {
    final nome = _campo.text.trim();
    if (nome.isEmpty) return;
    final valor = lerValor(_valor.text);
    _campo.clear();
    _valor.clear();
    _foco.requestFocus();
    final lista = _lista;
    await _mudar(
      () => FamiliaApi.adicionarCompra(nome, valor: valor, lista: lista),
    );
  }

  /// Where the held item started: letting go there opens its menu.
  int? _segurado;

  void _soltou(int onde) {
    final de = _segurado;
    _segurado = null;
    final itens = _compras?.itens ?? const <ItemCompra>[];
    if (de == null || de >= itens.length) return;
    // The list counts the gap below the item as its own place too.
    if (onde == de || onde == de + 1) _segurar(itens[de]);
  }

  /// Where the held tab started: letting go there edits it.
  int? _abaSegurada;

  void _soltouAba(int onde) {
    final de = _abaSegurada;
    _abaSegurada = null;
    final listas = _compras?.listas ?? const <ListaCompras>[];
    if (de == null || de >= listas.length) return;
    if (onde == de || onde == de + 1) _editarLista(listas[de]);
  }

  /// Only among its own group: dropped elsewhere, it goes back.
  Future<void> _reordenarAbas(int de, int para) async {
    final c = _compras;
    if (c == null) return;
    final listas = [...c.listas];
    final aba = listas.removeAt(de);
    listas.insert(para, aba);
    final grupos = [for (final l in listas) l.grupo];
    for (var i = 1; i < grupos.length; i++) {
      if (grupos[i] < grupos[i - 1]) return;
    }
    setState(
      () => _compras = Compras(
        itens: c.itens,
        listas: listas,
        total: c.total,
        eu: c.eu,
      ),
    );
    final ids = [
      for (final l in listas)
        if (l.grupo == aba.grupo) l.id,
    ];
    await _mudar(() => FamiliaApi.ordenarListas(ids));
  }

  Future<void> _reordenar(int de, int para) async {
    final c = _compras;
    if (c == null) return;
    final itens = [...c.itens];
    itens.insert(para, itens.removeAt(de));
    setState(
      () => _compras = Compras(
        itens: itens,
        listas: c.listas,
        total: c.total,
        eu: c.eu,
      ),
    );
    final lista = _lista;
    final ids = [for (final i in itens) i.id];
    await _mudar(() => FamiliaApi.ordenarCompras(ids, lista: lista));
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

  /// Asks a list's name and whether it is only mine: [atual] to edit,
  /// else a new one.
  Future<_Resposta?> _nome({ListaCompras? atual}) => showDialog<_Resposta>(
    context: context,
    builder: (_) => _NomeDaLista(atual: atual, eu: _compras?.eu),
  );

  Future<void> _novaLista() async {
    final r = await _nome();
    final nome = r?.nome.trim() ?? '';
    if (r == null || nome.isEmpty || !mounted) return;
    String? id;
    if (await mudarNoServidor(
      context,
      () async => id = await FamiliaApi.novaLista(nome, soMinha: r.soMinha),
    )) {
      await _abrir(id!);
    }
  }

  Future<void> _perfil() async {
    if (await editarPerfil(context)) await _carregar();
  }

  /// Holding a tab: rename it, or delete it with its items (never the
  /// Mercado). Someone else's stays as it is.
  Future<void> _editarLista(ListaCompras l) async {
    if (l.travada) return;
    final r = await _nome(atual: l);
    if (r == null || !mounted) return;
    if (r.apagar) {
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
    final novo = r.nome.trim();
    final soMinha = r.soMinha != (l.dona != null) ? r.soMinha : null;
    if (novo.isEmpty || (novo == l.nome && soMinha == null)) return;
    await _mudar(() => FamiliaApi.renomearLista(l.id, novo, soMinha: soMinha));
  }

  /// Holding an item and letting go: edit, move or delete it.
  Future<void> _segurar(ItemCompra item) async {
    final outras = [
      for (final l in _compras?.listas ?? const <ListaCompras>[])
        if (l.id != _lista && !l.travada) l,
    ];
    final acao = await showModalBottomSheet<String>(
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
                item.nome,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Editar'),
              onTap: () => Navigator.pop(context, 'editar'),
            ),
            if (outras.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.drive_file_move_outline),
                title: const Text('Mover'),
                onTap: () => Navigator.pop(context, 'mover'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Apagar'),
              onTap: () => Navigator.pop(context, 'apagar'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (acao) {
      case 'editar':
        final r = await showDialog<(String, double?)>(
          context: context,
          builder: (_) => _EditarItem(item: item),
        );
        if (r == null) return;
        final nome = r.$1.trim();
        if (nome.isEmpty || (nome == item.nome && r.$2 == item.valor)) return;
        await _mudar(() => FamiliaApi.editarCompra(item.id, nome, r.$2));
      case 'mover':
        await _mover(item, outras);
      case 'apagar':
        if (await _confirmar('Apagar?', item.nome, 'Apagar')) {
          await _mudar(() => FamiliaApi.apagarCompra(item.id));
        }
    }
  }

  /// To which other list.
  Future<void> _mover(ItemCompra item, List<ListaCompras> outras) async {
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
      child: ReorderableListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        buildDefaultDragHandles: false,
        itemCount: listas.length,
        onReorderStart: (i) => _abaSegurada = i,
        onReorderEnd: _soltouAba,
        onReorderItem: _reordenarAbas,
        footer: ActionChip(
          avatar: const Icon(Icons.add, size: 18),
          label: const Text('Nova lista'),
          onPressed: _novaLista,
        ),
        itemBuilder: (context, n) {
          final l = listas[n];
          final aba = Padding(
            key: ValueKey(l.id),
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              avatar: l.dona == null
                  ? null
                  : AvatarPessoa(pessoa: l.dona!, tamanho: 20),
              label: Text(l.abertos == 0 ? l.nome : '${l.nome} · ${l.abertos}'),
              selected: l.id == _lista,
              showCheckmark: false,
              onSelected: (_) => _abrir(l.id),
            ),
          );
          // Someone else's tab is only opened.
          return l.travada
              ? aba
              : ReorderableDelayedDragStartListener(
                  key: ValueKey(l.id),
                  index: n,
                  child: aba,
                );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final itens = _compras?.itens ?? const <ItemCompra>[];
    final travada = _travada;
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
                  if (_compras?.total case final t?)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(
                        t.falta == t.todos
                            ? _reais(t.todos)
                            : '${_reais(t.falta)} de ${_reais(t.todos)}',
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                  IconButton(
                    tooltip: 'Limpar comprados',
                    icon: const Icon(Icons.remove_done),
                    onPressed: !travada && itens.any((i) => i.comprado)
                        ? _limpar
                        : null,
                  ),
                  if (_compras?.eu != null)
                    IconButton(
                      tooltip: 'Perfil',
                      onPressed: _perfil,
                      icon: AvatarPessoa(pessoa: _compras!.eu!, tamanho: 28),
                    ),
                ],
              ),
            ),
            _abas(),
            if (!travada)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 4, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('item novo'),
                        controller: _campo,
                        focusNode: _foco,
                        textCapitalization: TextCapitalization.sentences,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(
                          hintText: 'Adicionar item',
                        ),
                        onSubmitted: (_) => _adicionar(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 96,
                      child: TextField(
                        key: const ValueKey('valor novo'),
                        controller: _valor,
                        keyboardType: getAmountInputKeyboardType(),
                        textInputAction: TextInputAction.done,
                        textAlign: TextAlign.end,
                        decoration: const InputDecoration(hintText: 'R\$'),
                        onSubmitted: (_) => _adicionar(),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Adicionar',
                      icon: const Icon(Icons.add),
                      onPressed: _adicionar,
                    ),
                  ],
                ),
              ),
            Flexible(
              child: travada
                  ? ListView(
                      shrinkWrap: true,
                      children: [for (final i in itens) CompraLinha(item: i)],
                    )
                  : ReorderableListView.builder(
                      shrinkWrap: true,
                      buildDefaultDragHandles: false,
                      itemCount: itens.length,
                      onReorderStart: (i) => _segurado = i,
                      onReorderEnd: _soltou,
                      onReorderItem: _reordenar,
                      itemBuilder: (context, n) {
                        final i = itens[n];
                        return ReorderableDelayedDragStartListener(
                          key: ValueKey(i.id),
                          index: n,
                          child: CompraLinha(
                            item: i,
                            onMarcar: (v) =>
                                _mudar(() => FamiliaApi.marcarCompra(i.id, v)),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

String _numero(double v) => NumberFormat.decimalPatternDigits(
  locale: 'pt_BR',
  decimalDigits: v == v.roundToDouble() ? 0 : 2,
).format(v);

String _reais(double v) => 'R\$ ${_numero(v)}';

/// A typed value ("1.234,56", "12,5", "12.5", "R\$ 2.400"); empty, zero or
/// unreadable is none.
double? lerValor(String texto) {
  var t = texto.replaceAll(RegExp(r'[R$\s]'), '');
  if (t.contains(',')) {
    t = t.replaceAll('.', '').replaceAll(',', '.');
  } else if (RegExp(r'^\d{1,3}(\.\d{3})+$').hasMatch(t)) {
    // "2.400": the dot groups thousands.
    t = t.replaceAll('.', '');
  }
  final v = double.tryParse(t);
  return v == null || !v.isFinite || v <= 0 ? null : v;
}

/// An item's name and value.
class _EditarItem extends StatefulWidget {
  const _EditarItem({required this.item});

  final ItemCompra item;

  @override
  State<_EditarItem> createState() => _EditarItemState();
}

class _EditarItemState extends State<_EditarItem> {
  late final _campo = TextEditingController(text: widget.item.nome);
  late final _valor = TextEditingController(
    text: widget.item.valor == null ? '' : _numero(widget.item.valor!),
  );

  void _pronto() =>
      Navigator.pop(context, (_campo.text, lerValor(_valor.text)));

  @override
  void dispose() {
    _campo.dispose();
    _valor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Item'),
    content: Row(
      children: [
        Expanded(
          child: TextField(
            controller: _campo,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            onSubmitted: (_) => _pronto(),
          ),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 96,
          child: TextField(
            key: const ValueKey('valor do item'),
            controller: _valor,
            keyboardType: getAmountInputKeyboardType(),
            textAlign: TextAlign.end,
            decoration: const InputDecoration(hintText: 'R\$'),
            onSubmitted: (_) => _pronto(),
          ),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      TextButton(onPressed: _pronto, child: const Text('Salvar')),
    ],
  );
}

/// What the list's dialog answers.
class _Resposta {
  const _Resposta({this.nome = '', this.soMinha = false, this.apagar = false});

  final String nome;
  final bool soMinha;
  final bool apagar;
}

/// A list's name and whether it is only mine: new ("Criar") or to edit
/// ("Salvar", and "Apagar" but for the Mercado). The Mercado is everyone's.
class _NomeDaLista extends StatefulWidget {
  const _NomeDaLista({this.atual, this.eu});

  final ListaCompras? atual;
  final Pessoa? eu;

  @override
  State<_NomeDaLista> createState() => _NomeDaListaState();
}

class _NomeDaListaState extends State<_NomeDaLista> {
  late final _campo = TextEditingController(text: widget.atual?.nome);
  late bool _soMinha = widget.atual?.dona != null;

  bool get _mercado => widget.atual?.id == FamiliaApi.mercado;

  void _pronto() => Navigator.pop(
    context,
    _Resposta(nome: _campo.text, soMinha: _soMinha && !_mercado),
  );

  @override
  void dispose() {
    _campo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.atual == null ? 'Nova lista' : 'Lista'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _campo,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Nome'),
          onSubmitted: (_) => _pronto(),
        ),
        if (!_mercado) ...[
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: widget.eu == null
                ? null
                : AvatarPessoa(pessoa: widget.eu!, tamanho: 28),
            title: const Text('Só minha'),
            value: _soMinha,
            onChanged: (v) => setState(() => _soMinha = v),
          ),
        ],
      ],
    ),
    actions: [
      if (widget.atual != null && !_mercado)
        TextButton(
          onPressed: () =>
              Navigator.pop(context, const _Resposta(apagar: true)),
          child: const Text('Apagar'),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      TextButton(
        onPressed: _pronto,
        child: Text(widget.atual == null ? 'Criar' : 'Salvar'),
      ),
    ],
  );
}

/// One item and its value: only the box marks it, with a target wider than
/// the box but never the whole row; the rest of the row is there to be held.
class CompraLinha extends StatelessWidget {
  const CompraLinha({super.key, required this.item, this.onMarcar});

  final ItemCompra item;

  /// Null: someone else's list, only seen.
  final ValueChanged<bool>? onMarcar;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final estilo = item.comprado
        ? TextStyle(
            decoration: TextDecoration.lineThrough,
            color: theme.disabledColor,
          )
        : null;
    return Row(
      children: [
        InkResponse(
          key: ValueKey('marcar ${item.nome}'),
          radius: 28,
          onTap: onMarcar == null ? null : () => onMarcar!(!item.comprado),
          child: SizedBox(
            width: 56,
            height: 48,
            child: Center(
              child: Checkbox(
                value: item.comprado,
                onChanged: onMarcar == null ? null : (v) => onMarcar!(v!),
              ),
            ),
          ),
        ),
        Expanded(
          // Transparent but solid: holding anywhere on the row counts.
          child: ColoredBox(
            color: Colors.transparent,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, 12, 16, 12),
              child: Row(
                children: [
                  Expanded(child: Text(item.nome, style: estilo)),
                  if (item.valor case final v?)
                    Padding(
                      padding: const EdgeInsets.only(left: 12),
                      child: Text(
                        _reais(v),
                        style:
                            estilo ??
                            TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
