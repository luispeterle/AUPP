import 'package:flutter/material.dart';

import 'livro-page.dart';
import 'livros-api.dart';
import 'livros-comum.dart';
import 'livros-tema.dart';

/// The panel's Library (`Library.jsx`): greeting, three numbers, the four
/// status tabs; "continue reading" cards in Lendo, rows (a grid when wide)
/// in the others.
class BibliotecaView extends StatefulWidget {
  const BibliotecaView({super.key, this.carregar});

  final Future<Biblioteca> Function()? carregar;

  @override
  State<BibliotecaView> createState() => _BibliotecaViewState();
}

const _vazias = {
  'lendo': (Icons.menu_book_outlined, 'Nada em leitura'),
  'pausado': (Icons.pause_circle_outline, 'Nenhum livro pausado'),
  'terminado': (Icons.check_circle_outline, 'Nenhum livro terminado ainda'),
  'abandonado': (Icons.cancel_outlined, 'Nada abandonado'),
};

class _BibliotecaViewState extends State<BibliotecaView> {
  String _aba = 'lendo';

  @override
  Widget build(BuildContext context) => Carregando<Biblioteca>(
    carregar: widget.carregar ?? LivrosApi.biblioteca,
    situacao: (b) => b.situacao,
    construir: (context, b, recarregar) {
      final c = CoresLivros.of(context);
      final aba = b.abas.where((a) => a.id == _aba).firstOrNull ?? b.abas.firstOrNull;
      final largo = MediaQuery.sizeOf(context).width >= 768;
      return RefreshIndicator(
        onRefresh: recarregar,
        color: c.b(500),
        child: ListView(
          padding: EdgeInsets.fromLTRB(largo ? 32 : 16, 24, largo ? 32 : 16, 24),
          children: [
            Sobrancelha(b.saudacao, tamanho: 24),
            const SizedBox(height: 4),
            Text('Sua biblioteca', style: estiloTitulo(context, largo ? 36 : 30)),
            if (b.resumo.isNotEmpty) _Resumo(b.resumo),
            const SizedBox(height: 20),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final a in b.abas) _BotaoAba(aba: a, ativa: a.id == aba?.id, onTap: () => setState(() => _aba = a.id)),
                ],
              ),
            ),
            if (b.vazia)
              const Vazio(icone: Icons.menu_book_outlined, nota: 'Vamos ler', titulo: 'Nenhum livro sincronizado')
            else if (aba == null || aba.livros.isEmpty)
              Vazio(icone: _vazias[aba?.id]?.$1 ?? Icons.menu_book_outlined, titulo: _vazias[aba?.id]?.$2 ?? 'Nada aqui')
            else if (aba.id == 'lendo')
              for (final l in aba.livros) _CartaoLendo(l)
            else if (largo)
              _Grade(aba.livros)
            else
              ...[
                for (final (i, l) in aba.livros.indexed) ...[
                  if (i > 0) Divider(height: 1, color: c.s(200)),
                  _Linha(l),
                ],
              ],
          ],
        ),
      );
    },
  );
}

class _Resumo extends StatelessWidget {
  const _Resumo(this.numeros);
  final List<Bloco> numeros;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return Cartao(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: IntrinsicHeight(
        child: Row(
          children: [
            for (final (i, n) in numeros.indexed) ...[
              if (i > 0) VerticalDivider(width: 1, color: c.s(200)),
              Expanded(
                child: Column(
                  children: [
                    Text(n.valor, style: estiloTitulo(context, 20, forte: true)),
                    Text(n.rotulo, style: estiloPequeno(context)),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BotaoAba extends StatelessWidget {
  const _BotaoAba({required this.aba, required this.ativa, required this.onTap});
  final Aba aba;
  final bool ativa;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final cor = ativa ? c.b(700) : c.s(500);
    return InkWell(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(right: 20),
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(width: 2, color: ativa ? c.b(500) : Colors.transparent))),
        child: Row(
          children: [
            Text(aba.nome, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: cor)),
            const SizedBox(width: 6),
            Text('${aba.total}', style: TextStyle(fontSize: 12, color: cor, fontFeatures: const [FontFeature.tabularFigures()])),
          ],
        ),
      ),
    );
  }
}

/// `ReadingCard`.
class _CartaoLendo extends StatelessWidget {
  const _CartaoLendo(this.livro);
  final LivroResumo livro;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final largura = MediaQuery.sizeOf(context).width;
    return GestureDetector(
      onTap: () => abrirLivro(context, livro.doc),
      child: Cartao(
        margem: const EdgeInsets.only(top: 20),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Capa(livro: livro, largura: largura >= 768 ? 160 : largura >= 640 ? 144 : 112),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(livro.soHistorico ? 'Histórico de leitura' : 'Continuar lendo',
                        style: estiloPequeno(context, cor: c.b(600), peso: FontWeight.w500)),
                    const SizedBox(height: 8),
                    Text(livro.titulo, maxLines: 3, overflow: TextOverflow.ellipsis, style: estiloTitulo(context, 20, forte: true)),
                    Text(livro.autor, maxLines: 1, overflow: TextOverflow.ellipsis, style: estiloPequeno(context, tamanho: 14)),
                    const Spacer(),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Text(livro.soHistorico ? 'Leitura antiga' : pct(livro.percentual),
                            style: estiloPequeno(context, cor: c.b(600), peso: FontWeight.w600)),
                        const Spacer(),
                        Text(livro.sincronizadoTexto ?? '', style: estiloPequeno(context)),
                      ],
                    ),
                    if (!livro.soHistorico) ...[const SizedBox(height: 6), BarraProgresso(valor: livro.percentual ?? 0)],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// `Row`: a small cover, title, author and progress.
class _Linha extends StatelessWidget {
  const _Linha(this.livro);
  final LivroResumo livro;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () => abrirLivro(context, livro.doc),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Capa(livro: livro, largura: 48),
          const SizedBox(width: 12),
          Expanded(child: _Textos(livro)),
        ],
      ),
    ),
  );
}

class _Textos extends StatelessWidget {
  const _Textos(this.livro);
  final LivroResumo livro;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(livro.titulo, maxLines: 1, overflow: TextOverflow.ellipsis, style: estiloTitulo(context, 15, forte: true)),
      Text(livro.autor, maxLines: 1, overflow: TextOverflow.ellipsis, style: estiloPequeno(context)),
      const SizedBox(height: 8),
      if (livro.soHistorico)
        Text('Leitura antiga', style: estiloPequeno(context))
      else
        Row(
          children: [
            Expanded(child: BarraProgresso(valor: livro.percentual ?? 0)),
            SizedBox(width: 40, child: Text(pct(livro.percentual), textAlign: TextAlign.right, style: estiloMono(context, 11))),
          ],
        ),
    ],
  );
}

/// The wide layout: a grid of covers.
class _Grade extends StatelessWidget {
  const _Grade(this.livros);
  final List<LivroResumo> livros;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 32),
    child: LayoutBuilder(
      builder: (context, c) {
        final colunas = c.maxWidth >= 1280 ? 6 : c.maxWidth >= 1024 ? 5 : 4;
        final largura = (c.maxWidth - 24 * (colunas - 1)) / colunas;
        return Wrap(
          spacing: 24,
          runSpacing: 32,
          children: [
            for (final l in livros)
              SizedBox(
                width: largura,
                child: InkWell(
                  onTap: () => abrirLivro(context, l.doc),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [Capa(livro: l, largura: largura), const SizedBox(height: 10), _Textos(l)],
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}
