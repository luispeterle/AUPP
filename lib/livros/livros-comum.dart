import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'livros-api.dart';
import 'livros-tema.dart';

/// The panel's `Card`: surface, small radius, a faint ring.
class Cartao extends StatelessWidget {
  const Cartao({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.margem = const EdgeInsets.only(top: 16), this.onTap});

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margem;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return Padding(
      padding: margem,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.superficie,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c.s(950).withValues(alpha: 0.05)),
        ),
        child: onTap == null
            ? Padding(padding: padding, child: child)
            : Material(
                type: MaterialType.transparency,
                child: InkWell(borderRadius: BorderRadius.circular(6), onTap: onTap, child: Padding(padding: padding, child: child)),
              ),
      ),
    );
  }
}

/// The panel's `ProgressBar`.
class BarraProgresso extends StatelessWidget {
  const BarraProgresso({super.key, required this.valor, this.altura = 6});

  final double valor;
  final double altura;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(altura),
      child: SizedBox(
        height: altura,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: c.s(200)),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: valor.clamp(0.0, 1.0),
              child: ColoredBox(color: c.b(500)),
            ),
          ],
        ),
      ),
    );
  }
}

String pct(double? p) => p == null ? '' : '${(p * 100).round()}%';

/// The panel's handwritten margin note (`Eyebrow`): Caveat, tilted 1°.
class Sobrancelha extends StatelessWidget {
  const Sobrancelha(this.texto, {super.key, this.tamanho = 20});

  final String texto;
  final double tamanho;

  @override
  Widget build(BuildContext context) => Transform.rotate(
    angle: -math.pi / 180,
    alignment: Alignment.centerLeft,
    child: Text(
      texto,
      style: TextStyle(
        fontFamily: FontesLivros.mao,
        fontSize: tamanho,
        fontWeight: FontWeight.w500,
        height: 1.2,
        color: CoresLivros.of(context).b(600),
      ),
    ),
  );
}

/// A book cover from the AUPP API, else the panel's e-ink "title page".
class Capa extends StatefulWidget {
  const Capa({super.key, required this.livro, required this.largura, this.carregar});

  final LivroResumo livro;
  final double largura;

  /// Tests pass their own covers.
  final Future<Uint8List?> Function(String doc)? carregar;

  @override
  State<Capa> createState() => _CapaState();
}

class _CapaState extends State<Capa> {
  Future<Uint8List?>? _bytes;

  @override
  void initState() {
    super.initState();
    _pedir();
  }

  @override
  void didUpdateWidget(Capa old) {
    super.didUpdateWidget(old);
    if (old.livro.doc != widget.livro.doc) _pedir();
  }

  void _pedir() {
    _bytes = widget.livro.temCapa ? (widget.carregar ?? LivrosApi.capa)(widget.livro.doc) : null;
  }

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final w = widget.largura;
    // Drawn at a full cover's size, then shrunk: a small cover is the big one in miniature, as in the panel.
    const base = 112.0;
    final desenho = Container(
      width: math.max(w, base),
      height: math.max(w, base) * 1.5,
      color: c.capa,
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: Text(
              widget.livro.titulo,
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: FontesLivros.titulo, fontWeight: FontWeight.w600, fontSize: 14, height: 1.15, color: c.s(800)),
            ),
          ),
          const Spacer(),
          Text(
            widget.livro.autor,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10.5, height: 1.15, color: c.s(500)),
          ),
        ],
      ),
    );
    final pagina = w >= base ? desenho : FittedBox(fit: BoxFit.fill, child: desenho);
    return Container(
      width: w,
      height: w * 1.5,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: c.s(950).withValues(alpha: 0.10)),
        boxShadow: Theme.of(context).brightness == Brightness.dark
            ? null
            : [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 2, offset: const Offset(0, 1))],
      ),
      clipBehavior: Clip.antiAlias,
      child: _bytes == null
          ? pagina
          : FutureBuilder<Uint8List?>(
              future: _bytes,
              builder: (context, s) => s.data == null
                  ? pagina
                  : Image.memory(s.data!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => pagina),
            ),
    );
  }
}

/// The panel's `Tiles`: a grid of label over value.
class Blocos extends StatelessWidget {
  const Blocos(this.blocos, {super.key, this.colunas = 2});

  final List<Bloco> blocos;
  final int colunas;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final linhas = <Widget>[];
    for (var i = 0; i < blocos.length; i += colunas) {
      linhas.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var k = 0; k < colunas; k++) ...[
                if (k > 0) SizedBox(width: 1, child: ColoredBox(color: c.s(100))),
                Expanded(
                  child: i + k < blocos.length
                      ? Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(blocos[i + k].rotulo, style: estiloPequeno(context)),
                              const SizedBox(height: 2),
                              Text(blocos[i + k].valor, style: estiloTitulo(context, 20, forte: true)),
                            ],
                          ),
                        )
                      : const SizedBox(),
                ),
              ],
            ],
          ),
        ),
      );
      if (i + colunas < blocos.length) linhas.add(SizedBox(height: 1, child: ColoredBox(color: c.s(100))));
    }
    return Cartao(padding: EdgeInsets.zero, child: Column(children: linhas));
  }
}

/// The panel's `EmptyState`: three book spines on a shelf, a note, a title.
class Vazio extends StatelessWidget {
  const Vazio({super.key, required this.icone, this.nota, required this.titulo, this.texto, this.acao});

  final IconData icone;
  final String? nota;
  final String titulo;
  final String? texto;
  final Widget? acao;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    Widget lombada(double l, double a, double ang, Color cor) => Positioned(
      left: l,
      bottom: 6,
      child: Transform.rotate(
        angle: ang * math.pi / 180,
        child: Container(
          width: 26,
          height: a,
          decoration: BoxDecoration(color: cor, borderRadius: const BorderRadius.vertical(top: Radius.circular(4))),
        ),
      ),
    );
    return Cartao(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Column(
        children: [
          SizedBox(
            width: 144,
            height: 96,
            child: Stack(
              children: [
                lombada(16, 80, -6, c.b(200)),
                lombada(46, 64, -2, c.s(200)),
                lombada(90, 72, 6, c.b(300)),
                Positioned(left: 4, right: 4, bottom: 0, child: Container(height: 6, decoration: BoxDecoration(color: c.s(300), borderRadius: BorderRadius.circular(3)))),
                Align(
                  alignment: const Alignment(0, -0.75),
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(color: c.superficie, shape: BoxShape.circle, border: Border.all(color: c.s(950).withValues(alpha: 0.1))),
                    child: Icon(icone, size: 24, color: c.b(600)),
                  ),
                ),
              ],
            ),
          ),
          if (nota != null) ...[const SizedBox(height: 20), Text(nota!, style: estiloPequeno(context, tamanho: 14))],
          SizedBox(height: nota != null ? 4 : 20),
          Text(titulo, textAlign: TextAlign.center, style: estiloTitulo(context, 20, forte: true)),
          if (texto != null) ...[
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Text(texto!, textAlign: TextAlign.center, style: estiloPequeno(context, tamanho: 14).copyWith(height: 1.5)),
            ),
          ],
          if (acao != null) ...[const SizedBox(height: 20), acao!],
        ],
      ),
    );
  }
}

/// The pill button of an empty state (`EmptyAction`).
class BotaoPilula extends StatelessWidget {
  const BotaoPilula({super.key, required this.texto, required this.onTap});

  final String texto;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FilledButton(
    style: FilledButton.styleFrom(
      backgroundColor: CoresLivros.of(context).b(500),
      foregroundColor: Colors.white,
      shape: const StadiumBorder(),
      textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
    ),
    onPressed: onTap,
    child: Text(texto),
  );
}

/// What a screen shows when it has no data: no sync account, or the
/// crosspoint didn't answer.
class SemDados extends StatelessWidget {
  const SemDados({super.key, required this.situacao, this.onTentar});

  final Situacao situacao;
  final VoidCallback? onTentar;

  @override
  Widget build(BuildContext context) => situacao == Situacao.semConta
      ? const Vazio(icone: Icons.person_off_outlined, titulo: 'Sem conta no sync')
      : Vazio(
          icone: Icons.cloud_off_outlined,
          titulo: 'O crosspoint não respondeu',
          acao: onTentar == null ? null : BotaoPilula(texto: 'Tentar de novo', onTap: onTentar!),
        );
}

/// Loads [carregar] and shows [construir], or [SemDados] / a spinner.
class Carregando<T> extends StatefulWidget {
  const Carregando({super.key, required this.carregar, required this.situacao, required this.construir});

  final Future<T> Function() carregar;
  final Situacao Function(T) situacao;
  final Widget Function(BuildContext context, T dados, Future<void> Function() recarregar) construir;

  @override
  State<Carregando<T>> createState() => _CarregandoState<T>();
}

class _CarregandoState<T> extends State<Carregando<T>> {
  late Future<T> _f = widget.carregar();

  Future<void> _recarregar() async {
    final f = widget.carregar();
    setState(() {
      _f = f;
    });
    await f.catchError((_) => null as T);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: _f,
    builder: (context, s) {
      // Asking again keeps what is on screen until the answer comes.
      if (s.connectionState != ConnectionState.done && !s.hasData) {
        return Center(child: Padding(padding: const EdgeInsets.all(48), child: CircularProgressIndicator(color: CoresLivros.of(context).b(500))));
      }
      final dados = s.data;
      if (s.hasError || dados == null || widget.situacao(dados) != Situacao.ok) {
        final sit = dados == null ? Situacao.foraDoAr : widget.situacao(dados);
        return ListView(padding: const EdgeInsets.all(16), children: [SemDados(situacao: sit, onTentar: _recarregar)]);
      }
      return widget.construir(context, dados, _recarregar);
    },
  );
}

/// Section heading of a screen (`font-display text-xl`).
class TituloSecao extends StatelessWidget {
  const TituloSecao(this.texto, {super.key, this.topo = 32, this.acao});

  final String texto;
  final double topo;
  final Widget? acao;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: topo),
    child: Row(
      children: [
        Expanded(child: Text(texto, style: estiloTitulo(context, 20))),
        ?acao,
      ],
    ),
  );
}
