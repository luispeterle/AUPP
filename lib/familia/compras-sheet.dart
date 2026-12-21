import 'dart:async';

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
/// lista" last; holding a tab renames or deletes it), add on top, the open
/// items, then the bought ones struck through; holding an item edits, moves
/// or deletes it. The total of the values written in the names ("R\$ 50")
/// sits on the title row. A list that is one person's only carries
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

  /// Holding an item: edit, move or delete it.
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
        final nome = (await showDialog<String>(
          context: context,
          builder: (_) => _NomeDoItem(atual: item.nome),
        ))?.trim();
        if (nome == null || nome.isEmpty || nome == item.nome) return;
        await _mudar(() => FamiliaApi.editarCompra(item.id, nome));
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
                  avatar: l.dona == null
                      ? null
                      : AvatarPessoa(pessoa: l.dona!, tamanho: 20),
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
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  controller: _campo,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    hintText: 'Adicionar item',
                    suffixIcon: IconButton(
                      tooltip: 'Adicionar',
                      icon: const Icon(Icons.add),
                      onPressed: _adicionar,
                    ),
                  ),
                  onSubmitted: (_) => _adicionar(),
                ),
              ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final i in itens)
                    if (travada)
                      CompraLinha(item: i)
                    else
                      CompraLinha(
                        item: i,
                        onMarcar: (v) =>
                            _mudar(() => FamiliaApi.marcarCompra(i.id, v)),
                        onSegurar: () => _segurar(i),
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

String _reais(double v) =>
    'R\$ ${NumberFormat.decimalPatternDigits(locale: 'pt_BR', decimalDigits: v == v.roundToDouble() ? 0 : 2).format(v)}';

/// An item's new name.
class _NomeDoItem extends StatefulWidget {
  const _NomeDoItem({required this.atual});

  final String atual;

  @override
  State<_NomeDoItem> createState() => _NomeDoItemState();
}

class _NomeDoItemState extends State<_NomeDoItem> {
  late final _campo = TextEditingController(text: widget.atual);

  @override
  void dispose() {
    _campo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Item'),
    content: TextField(
      controller: _campo,
      autofocus: true,
      textCapitalization: TextCapitalization.sentences,
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _campo.text),
        child: const Text('Salvar'),
      ),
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

/// One item: only the box marks it, with a target wider than the box but
/// never the whole row.
class CompraLinha extends StatelessWidget {
  const CompraLinha({
    super.key,
    required this.item,
    this.onMarcar,
    this.onSegurar,
  });

  final ItemCompra item;

  /// Null: someone else's list, only seen.
  final ValueChanged<bool>? onMarcar;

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
