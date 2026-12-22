import 'dart:async';

import 'package:aupp/services/home-widget-service.dart';
import 'package:flutter/material.dart';

import 'compartilhar-livros.dart';
import 'livros-api.dart';
import 'livros-comum.dart';
import 'livros-tema.dart';

/// The statuses a book can be given, as the panel's picker lists them.
const statusLivro = {'lendo': 'Lendo', 'pausado': 'Pausado', 'terminado': 'Terminado', 'abandonado': 'Abandonado'};

/// Runs [edicao]; when the crosspoint takes it, the screen and the widget ask again, otherwise a note says so.
Future<void> aplicarEdicao(BuildContext context, Future<bool> edicao, {Future<void> Function()? recarregar}) async {
  final aviso = ScaffoldMessenger.maybeOf(context);
  if (!await edicao) {
    aviso?.showSnackBar(const SnackBar(content: Text('Não deu para salvar. Tente de novo.')));
    return;
  }
  await recarregar?.call();
  unawaited(HomeWidgetService.refreshLivros());
}

/// The status pill: a tap lists the statuses, and "Automático" goes back to what the progress says.
class SeloStatus extends StatelessWidget {
  const SeloStatus({super.key, required this.status, required this.onEscolher});
  final String? status;
  final ValueChanged<String?> onEscolher;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return PopupMenuButton<String>(
      tooltip: 'Status de leitura',
      position: PopupMenuPosition.under,
      onSelected: (s) => onEscolher(s == 'auto' ? null : s),
      itemBuilder: (_) => [
        for (final MapEntry(:key, :value) in statusLivro.entries)
          CheckedPopupMenuItem(value: key, checked: key == status, child: Text(value)),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'auto', child: Text('Automático')),
      ],
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 4, 6, 4),
        decoration: BoxDecoration(color: c.b(50), borderRadius: BorderRadius.circular(99)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(statusLivro[status] ?? 'Sem status', style: estiloPequeno(context, cor: c.b(700), peso: FontWeight.w600)),
            Icon(Icons.arrow_drop_down, size: 18, color: c.b(700)),
          ],
        ),
      ),
    );
  }
}

/// "Editar detalhes": title and author, for a book that came without them or wrong.
Future<({String titulo, String autor})?> pedirDetalhes(BuildContext context, LivroResumo l) => showDialog(
  context: context,
  builder: (_) => _Detalhes(titulo: l.titulo == 'Livro sem título' ? '' : l.titulo, autor: l.autor),
);

class _Detalhes extends StatefulWidget {
  const _Detalhes({required this.titulo, required this.autor});
  final String titulo;
  final String autor;

  @override
  State<_Detalhes> createState() => _DetalhesState();
}

class _DetalhesState extends State<_Detalhes> {
  late final _titulo = TextEditingController(text: widget.titulo);
  late final _autor = TextEditingController(text: widget.autor);

  @override
  void dispose() {
    _titulo.dispose();
    _autor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Editar detalhes'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(controller: _titulo, autofocus: true, decoration: const InputDecoration(labelText: 'Título'), onChanged: (_) => setState(() {})),
        const SizedBox(height: 8),
        TextField(controller: _autor, decoration: const InputDecoration(labelText: 'Autor')),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
      TextButton(
        onPressed: _titulo.text.trim().isEmpty ? null : () => Navigator.pop(context, (titulo: _titulo.text.trim(), autor: _autor.text.trim())),
        child: const Text('Salvar'),
      ),
    ],
  );
}

/// "Juntar um duplicado": picks the other copy, which then becomes part of [l].
Future<LivroResumo?> escolherDuplicado(BuildContext context, LivroResumo l, Future<List<LivroResumo>> outros) async {
  final escolhido = await showModalBottomSheet<LivroResumo>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.92,
      builder: (context, rolagem) => FutureBuilder<List<LivroResumo>>(
        future: outros,
        builder: (context, s) {
          final lista = s.data;
          if (lista == null) {
            return Center(child: s.hasError ? const Text('Não deu para carregar os livros.') : const CircularProgressIndicator());
          }
          return ListView(
            controller: rolagem,
            children: [
              Padding(padding: const EdgeInsets.fromLTRB(20, 20, 20, 8), child: Text('Juntar a ${l.titulo}', style: estiloTitulo(context, 20, forte: true))),
              for (final o in lista)
                ListTile(
                  leading: Capa(livro: o, largura: 32),
                  title: Text(o.titulo, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text([if (o.autor.isNotEmpty) o.autor, if (o.percentual case final p?) pct(p)].join(' · ')),
                  onTap: () => Navigator.pop(context, o),
                ),
            ],
          );
        },
      ),
    ),
  );
  if (escolhido == null || !context.mounted) return null;
  final sim = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Juntar "${escolhido.titulo}" a este livro?'),
      content: const Text('O progresso, os grifos e as estatísticas dele passam para este.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
        TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Juntar')),
      ],
    ),
  );
  return sim == true ? escolhido : null;
}

/// The year's goal: a number of books; "Remover" takes it away.
Future<({int? alvo})?> pedirMeta(BuildContext context, int ano, int? atual) => showDialog(
  context: context,
  builder: (_) => _MetaDialogo(ano: ano, atual: atual),
);

class _MetaDialogo extends StatefulWidget {
  const _MetaDialogo({required this.ano, this.atual});
  final int ano;
  final int? atual;

  @override
  State<_MetaDialogo> createState() => _MetaDialogoState();
}

class _MetaDialogoState extends State<_MetaDialogo> {
  late final _alvo = TextEditingController(text: widget.atual?.toString() ?? '');

  @override
  void dispose() {
    _alvo.dispose();
    super.dispose();
  }

  int? get _valor => int.tryParse(_alvo.text.trim()).takeIf((n) => n >= 1 && n <= 10000);

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Meta de ${widget.ano}'),
    content: TextField(
      controller: _alvo,
      autofocus: true,
      keyboardType: TextInputType.number,
      decoration: const InputDecoration(labelText: 'Livros no ano'),
      onChanged: (_) => setState(() {}),
    ),
    actions: [
      if (widget.atual != null) TextButton(onPressed: () => Navigator.pop(context, (alvo: null)), child: const Text('Remover')),
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
      TextButton(onPressed: _valor == null ? null : () => Navigator.pop(context, (alvo: _valor)), child: const Text('Salvar')),
    ],
  );
}

extension _Se on int? {
  int? takeIf(bool Function(int) teste) => this != null && teste(this!) ? this : null;
}

/// A clipping's ⋯: share it as an image, edit its note, delete it.
class MenuGrifo extends StatelessWidget {
  const MenuGrifo({super.key, required this.grifo, this.livro, this.edicoes = const EdicoesLivros(), this.recarregar});
  final Grifo grifo;
  final LivroResumo? livro;
  final EdicoesLivros edicoes;
  final Future<void> Function()? recarregar;

  Future<void> _nota(BuildContext context) async {
    final texto = await showDialog<String>(context: context, builder: (_) => _NotaDialogo(nota: grifo.nota ?? ''));
    if (texto == null || !context.mounted) return;
    await aplicarEdicao(context, edicoes.notaGrifo(grifo.doc, grifo.id, texto.trim().isEmpty ? null : texto.trim()), recarregar: recarregar);
  }

  Future<void> _apagar(BuildContext context) async {
    final sim = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Apagar este grifo?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Apagar'),
          ),
        ],
      ),
    );
    if (sim != true || !context.mounted) return;
    await aplicarEdicao(context, edicoes.apagarGrifo(grifo.doc, grifo.id), recarregar: recarregar);
  }

  void _compartilhar(BuildContext context) {
    final l = livro;
    final titulo = l?.titulo ?? '';
    final autor = l?.autor ?? '';
    abrirCompartilhar(
      context,
      FolhaCompartilhar(
        titulo: 'Compartilhar grifo',
        chave: grifo.id,
        arquivo: '${titulo.isEmpty ? 'Grifo' : titulo} grifo.png',
        texto: textoGrifo(grifo.texto, titulo, autor),
        desenhar: () async => imagemGrifo(
          citacao: grifo.texto,
          titulo: titulo,
          autor: autor,
          capitulo: grifo.capitulo,
          capa: l != null && l.temCapa ? await edicoes.capa(l.doc) : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return PopupMenuButton<String>(
      tooltip: 'Ações do grifo',
      icon: Icon(Icons.more_horiz, size: 20, color: c.s(500)),
      padding: EdgeInsets.zero,
      onSelected: (a) => switch (a) {
        'compartilhar' => _compartilhar(context),
        'nota' => _nota(context),
        _ => _apagar(context),
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'compartilhar', child: ListTile(leading: Icon(Icons.ios_share), title: Text('Compartilhar'), contentPadding: EdgeInsets.zero)),
        PopupMenuItem(value: 'nota', child: ListTile(leading: const Icon(Icons.edit_note), title: Text(grifo.nota == null ? 'Escrever nota' : 'Editar nota'), contentPadding: EdgeInsets.zero)),
        PopupMenuItem(
          value: 'apagar',
          child: ListTile(
            leading: Icon(Icons.delete_outline, color: Colors.red.shade700),
            title: Text('Apagar', style: TextStyle(color: Colors.red.shade700)),
            contentPadding: EdgeInsets.zero,
          ),
        ),
      ],
    );
  }
}

class _NotaDialogo extends StatefulWidget {
  const _NotaDialogo({required this.nota});
  final String nota;

  @override
  State<_NotaDialogo> createState() => _NotaDialogoState();
}

class _NotaDialogoState extends State<_NotaDialogo> {
  late final _texto = TextEditingController(text: widget.nota);

  @override
  void dispose() {
    _texto.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Nota do grifo'),
    content: TextField(controller: _texto, autofocus: true, minLines: 2, maxLines: 6, decoration: const InputDecoration(hintText: 'Sua nota')),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
      TextButton(onPressed: () => Navigator.pop(context, _texto.text), child: const Text('Salvar')),
    ],
  );
}
