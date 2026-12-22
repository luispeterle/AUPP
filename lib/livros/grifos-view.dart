import 'package:flutter/material.dart';

import 'edicoes-livros.dart';
import 'livro-page.dart';
import 'livros-api.dart';
import 'livros-comum.dart';
import 'livros-tema.dart';

/// The panel's Clippings (`Clippings.jsx`): the clipping of the day, a
/// search, then every clipping by book, each with share, note and delete.
class GrifosView extends StatefulWidget {
  const GrifosView({super.key, this.carregar, this.edicoes = const EdicoesLivros()});

  final Future<Grifos> Function()? carregar;
  final EdicoesLivros edicoes;

  @override
  State<GrifosView> createState() => _GrifosViewState();
}

class _GrifosViewState extends State<GrifosView> {
  String _busca = '';

  bool _bate(Grifo g, LivroResumo l) {
    final q = _busca.trim().toLowerCase();
    if (q.isEmpty) return true;
    return [g.texto, g.nota ?? '', g.legenda, l.titulo, l.autor].any((t) => t.toLowerCase().contains(q));
  }

  @override
  Widget build(BuildContext context) => Carregando<Grifos>(
    carregar: widget.carregar ?? LivrosApi.grifos,
    situacao: (g) => g.situacao,
    construir: (context, g, recarregar) {
      final c = CoresLivros.of(context);
      final largo = MediaQuery.sizeOf(context).width >= 768;
      final grupos = [
        for (final l in g.livros)
          if (l.grifos.where((x) => _bate(x, l.livro)).toList() case final gs when gs.isNotEmpty) GrifosDoLivro(l.livro, gs),
      ];
      return RefreshIndicator(
        onRefresh: recarregar,
        color: c.b(500),
        child: ListView(
          padding: EdgeInsets.fromLTRB(largo ? 32 : 16, 24, largo ? 32 : 16, 24),
          children: [
            Text('Grifos', style: estiloTitulo(context, largo ? 36 : 30)),
            if (g.livros.isEmpty)
              const Vazio(icone: Icons.format_quote_outlined, titulo: 'Nenhum grifo ainda')
            else ...[
              if (g.doDia case final d?) _DoDia(d),
              const SizedBox(height: 16),
              TextField(
                onChanged: (v) => setState(() => _busca = v),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Buscar nos grifos',
                  prefixIcon: Icon(Icons.search, color: c.s(400)),
                  filled: true,
                  fillColor: c.superficie,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: c.s(200))),
                  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: c.s(200))),
                ),
              ),
              for (final grupo in grupos) ...[
                const SizedBox(height: 24),
                _CabecalhoLivro(grupo.livro),
                for (final x in grupo.grifos) _Grifo(x, menu: MenuGrifo(grifo: x, livro: grupo.livro, edicoes: widget.edicoes, recarregar: recarregar)),
              ],
            ],
          ],
        ),
      );
    },
  );
}

class _DoDia extends StatelessWidget {
  const _DoDia(this.grifo);
  final Grifo grifo;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return Cartao(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Sobrancelha('Grifo do dia'),
          const SizedBox(height: 12),
          Text(grifo.texto, style: estiloTitulo(context, 20, forte: false).copyWith(letterSpacing: 0, height: 1.6, color: c.s(800))),
          if (grifo.nota case final n?) ...[
            const SizedBox(height: 12),
            Text(n, style: TextStyle(fontFamily: FontesLivros.mao, fontSize: 18, color: c.b(700))),
          ],
          if (grifo.livro case final l?) ...[const SizedBox(height: 20), _CabecalhoLivro(l)],
        ],
      ),
    );
  }
}

class _CabecalhoLivro extends StatelessWidget {
  const _CabecalhoLivro(this.livro);
  final LivroResumo livro;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () => abrirLivro(context, livro.doc),
    child: Row(
      children: [
        Capa(livro: livro, largura: 32),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(livro.titulo, maxLines: 1, overflow: TextOverflow.ellipsis, style: estiloPequeno(context, tamanho: 14, peso: FontWeight.w500, cor: CoresLivros.of(context).s(900))),
              Text(livro.autor, maxLines: 1, overflow: TextOverflow.ellipsis, style: estiloPequeno(context)),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Grifo extends StatelessWidget {
  const _Grifo(this.grifo, {required this.menu});
  final Grifo grifo;
  final Widget menu;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.s(200)))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(grifo.texto, style: estiloTitulo(context, 18).copyWith(letterSpacing: 0, height: 1.6, color: c.s(800))),
          if (grifo.nota case final n?) ...[
            const SizedBox(height: 12),
            Text(n, style: TextStyle(fontFamily: FontesLivros.mao, fontSize: 18, height: 1.3, color: c.b(700))),
          ],
          Row(children: [Expanded(child: Text(grifo.legenda, style: estiloPequeno(context))), menu]),
        ],
      ),
    );
  }
}
