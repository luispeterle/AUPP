import 'package:flutter/material.dart';

import 'edicoes-livros.dart';
import 'livros-api.dart';
import 'livros-comum.dart';
import 'livros-tema.dart';

/// Opens the book [doc] over the Livros screen.
Future<void> abrirLivro(BuildContext context, String doc) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(builder: (_) => Theme(data: Theme.of(context), child: LivroPage(doc: doc))));

/// The panel's Book page (`Book.jsx`): the status picker, the menu (edit
/// details, merge a duplicate) and each clipping's actions.
class LivroPage extends StatefulWidget {
  const LivroPage({super.key, required this.doc, this.carregar, this.edicoes = const EdicoesLivros()});

  final String doc;
  final Future<LivroDetalhe> Function(String doc)? carregar;
  final EdicoesLivros edicoes;

  @override
  State<LivroPage> createState() => _LivroPageState();
}

class _LivroPageState extends State<LivroPage> {
  LivroResumo? _livro;
  Future<void> Function()? _recarregar;

  Future<void> _menu(String acao) async {
    final l = _livro;
    if (l == null) return;
    final e = widget.edicoes;
    if (acao == 'detalhes') {
      final d = await pedirDetalhes(context, l);
      if (d == null || !mounted) return;
      await aplicarEdicao(context, e.info(l.doc, titulo: d.titulo, autor: d.autor), recarregar: _recarregar);
    } else {
      final outro = await escolherDuplicado(context, l, e.outrosLivros(l.doc));
      if (outro == null || !mounted) return;
      await aplicarEdicao(context, e.juntar(outro.doc, l.doc), recarregar: _recarregar);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      toolbarHeight: 44,
      actions: [
        PopupMenuButton<String>(
          tooltip: 'Mais',
          onSelected: _menu,
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'detalhes', child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Editar detalhes'), contentPadding: EdgeInsets.zero)),
            PopupMenuItem(value: 'juntar', child: ListTile(leading: Icon(Icons.merge), title: Text('Juntar um duplicado'), contentPadding: EdgeInsets.zero)),
          ],
        ),
      ],
    ),
    body: Carregando<LivroDetalhe>(
      carregar: () => (widget.carregar ?? LivrosApi.livro)(widget.doc),
      situacao: (d) => d.situacao,
      construir: (context, d, recarregar) {
        final l = d.livro;
        _livro = l;
        _recarregar = recarregar;
        if (l == null) {
          return ListView(padding: const EdgeInsets.all(16), children: const [Vazio(icone: Icons.search_off, titulo: 'Livro não encontrado')]);
        }
        final largo = MediaQuery.sizeOf(context).width >= 768;
        final cartoes = <Widget>[
          if (d.humores.isNotEmpty || d.generos.isNotEmpty || d.avisos.isNotEmpty) _Detalhes(d),
          if (d.estatisticas.isNotEmpty) Blocos(d.estatisticas),
          if (d.proximo case final p?) _Proximo(p),
        ];
        return RefreshIndicator(
          onRefresh: recarregar,
          color: CoresLivros.of(context).b(500),
          child: ListView(
            padding: EdgeInsets.fromLTRB(largo ? 32 : 16, 8, largo ? 32 : 16, 24),
            children: [
              _Cabecalho(
                d,
                l,
                largo: largo,
                onStatus: (s) => aplicarEdicao(context, widget.edicoes.status(l.doc, s), recarregar: recarregar),
              ),
              if (d.sobre case final s?) _Sobre(s),
              if (largo)
                Wrap(
                  spacing: 16,
                  children: [
                    for (final c in cartoes)
                      LayoutBuilder(builder: (context, _) => SizedBox(width: (MediaQuery.sizeOf(context).width - 64 - 16) / 2, child: c)),
                  ],
                )
              else
                ...cartoes,
              TituloSecao('Grifos'),
              if (d.grifos.isEmpty)
                Padding(padding: const EdgeInsets.only(top: 12), child: Text('Nenhum grifo neste livro', style: estiloPequeno(context, tamanho: 14)))
              else
                for (final g in d.grifos) _Grifo(g, menu: MenuGrifo(grifo: g, livro: l, edicoes: widget.edicoes, recarregar: recarregar)),
            ],
          ),
        );
      },
    ),
  );
}

class _Cabecalho extends StatelessWidget {
  const _Cabecalho(this.d, this.l, {required this.largo, required this.onStatus});
  final LivroDetalhe d;
  final LivroResumo l;
  final bool largo;
  final ValueChanged<String?> onStatus;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final largura = MediaQuery.sizeOf(context).width;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Capa(livro: l, largura: largura >= 1024 ? 208 : largo ? 176 : 112),
        SizedBox(width: largo ? 32 : 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l.titulo, style: estiloTitulo(context, largo ? 30 : 24, forte: true).copyWith(letterSpacing: -0.4)),
              const SizedBox(height: 4),
              Text(l.autor, style: estiloPequeno(context, tamanho: 14)),
              if (d.serieTexto case final s?) ...[const SizedBox(height: 4), Text(s, style: estiloPequeno(context))],
              if (d.notaPessoal case final n?) ...[
                const SizedBox(height: 4),
                Text('Sua nota: ${n % 1 == 0 ? n.toInt() : n} / 5', style: estiloPequeno(context, tamanho: 14, cor: c.s(600))),
              ],
              if (d.nota case final n?) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(Icons.star, size: 14, color: Color(0xFFF59E0B)),
                    const SizedBox(width: 4),
                    Text(n, style: estiloPequeno(context, cor: c.s(700), peso: FontWeight.w500)),
                    if (d.ano case final a?) Text(' · $a', style: estiloPequeno(context)),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              SeloStatus(status: l.status, onEscolher: onStatus),
              const SizedBox(height: 12),
              Text.rich(
                TextSpan(
                  style: estiloMono(context, 12),
                  children: l.soHistorico
                      ? const [TextSpan(text: 'Leitura antiga · sem posição sincronizada')]
                      : [
                          TextSpan(text: pct(l.percentual), style: TextStyle(fontWeight: FontWeight.w600, color: c.b(600))),
                          for (final t in [d.aparelho, l.sincronizadoTexto])
                            if (t != null && t.isNotEmpty) TextSpan(text: ' · $t'),
                        ],
                ),
              ),
              if (!l.soHistorico) ...[const SizedBox(height: 8), BarraProgresso(valor: l.percentual ?? 0)],
            ],
          ),
        ),
      ],
    );
  }
}

/// `About`: the description, clamped with "Ler mais".
class _Sobre extends StatefulWidget {
  const _Sobre(this.texto);
  final String texto;

  @override
  State<_Sobre> createState() => _SobreState();
}

class _SobreState extends State<_Sobre> {
  bool _aberto = false;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final estilo = estiloPequeno(context, tamanho: 14, cor: c.s(700)).copyWith(height: 1.7);
    return Cartao(
      child: LayoutBuilder(
        builder: (context, box) {
          final pinta = TextPainter(text: TextSpan(text: widget.texto, style: estilo), maxLines: 6, textDirection: TextDirection.ltr)
            ..layout(maxWidth: box.maxWidth);
          final longo = pinta.didExceedMaxLines;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Sobre este livro', style: estiloPequeno(context, peso: FontWeight.w500)),
              const SizedBox(height: 6),
              Text(widget.texto, style: estilo, maxLines: _aberto ? null : 6, overflow: _aberto ? null : TextOverflow.ellipsis),
              if (longo || _aberto)
                TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero, foregroundColor: c.b(600)),
                  onPressed: () => setState(() => _aberto = !_aberto),
                  child: Text(_aberto ? 'Mostrar menos' : 'Ler mais', style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// `Details`: moods as stickers, genres, content warnings.
class _Detalhes extends StatelessWidget {
  const _Detalhes(this.d);
  final LivroDetalhe d;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return Cartao(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (d.humores.isNotEmpty) ...[
            Text(
              'Humores${d.ritmo == null ? '' : ' · ${d.ritmo!.nome.toLowerCase()} ${d.ritmo!.emoji}'}',
              style: estiloPequeno(context, peso: FontWeight.w500),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [for (final h in d.humores) Adesivo(h, pequeno: true)]),
            const SizedBox(height: 16),
          ],
          if (d.generos.isNotEmpty) ...[
            Text('Gêneros', style: estiloPequeno(context, peso: FontWeight.w500)),
            const SizedBox(height: 4),
            Text(d.generos.join(' · '), style: estiloTitulo(context, 16).copyWith(letterSpacing: 0, color: c.s(800))),
          ],
          if (d.avisos.isNotEmpty)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('Avisos de conteúdo (${d.avisos.length})', style: estiloPequeno(context, peso: FontWeight.w500)),
                children: [Align(alignment: Alignment.centerLeft, child: Text(d.avisos.join(', '), style: estiloPequeno(context, cor: c.s(600))))],
              ),
            ),
        ],
      ),
    );
  }
}

/// A mood as an outlined sticker with a hard shadow (the panel's moods).
class Adesivo extends StatelessWidget {
  const Adesivo(this.humor, {super.key, this.pequeno = false, this.total});
  final Etiqueta humor;
  final bool pequeno;
  final int? total;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final sombra = pequeno ? 2.0 : 3.0;
    final etiqueta = Container(
      padding: EdgeInsets.symmetric(horizontal: pequeno ? 10 : 14, vertical: pequeno ? 4 : 6),
      decoration: BoxDecoration(
        color: c.superficie,
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: c.s(900), width: pequeno ? 1.5 : 2),
        boxShadow: [BoxShadow(color: c.s(900), offset: Offset(sombra, sombra))],
      ),
      child: Text('${humor.emoji} ${humor.nome}',
          style: TextStyle(fontSize: pequeno ? 12 : 16, fontWeight: FontWeight.w600, color: c.s(900))),
    );
    if (total == null) return etiqueta;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        etiqueta,
        Positioned(
          top: -10,
          right: -8,
          child: Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: c.b(500), shape: BoxShape.circle, border: Border.all(color: c.superficie, width: 2)),
            child: Text('$total', style: estiloMono(context, 9.5, cor: Colors.white)),
          ),
        ),
      ],
    );
  }
}

/// `NextInSeries`.
class _Proximo extends StatelessWidget {
  const _Proximo(this.p);
  final Proximo p;

  @override
  Widget build(BuildContext context) => Cartao(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(p.serie == null ? 'Próximo da série' : 'Próximo em ${p.serie}', style: estiloPequeno(context, peso: FontWeight.w500)),
        const SizedBox(height: 8),
        Text(p.titulo, style: estiloTitulo(context, 16, forte: true)),
        const SizedBox(height: 2),
        Text(
          [if (p.posicao != null) 'Livro ${p.posicao}', if (p.ano != null) '${p.ano}'].join(' · '),
          style: estiloPequeno(context),
        ),
      ],
    ),
  );
}

class _Grifo extends StatelessWidget {
  const _Grifo(this.g, {required this.menu});
  final Grifo g;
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
          SelectableText(g.texto, style: estiloTitulo(context, 18).copyWith(letterSpacing: 0, height: 1.6, color: c.s(800))),
          if (g.nota case final n?) ...[
            const SizedBox(height: 12),
            Text(n, style: TextStyle(fontFamily: FontesLivros.mao, fontSize: 18, color: c.b(700))),
          ],
          Row(
            children: [
              Expanded(child: Text(g.legenda, style: estiloPequeno(context))),
              menu,
            ],
          ),
        ],
      ),
    );
  }
}
