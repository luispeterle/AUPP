import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'livro-page.dart';
import 'livros-api.dart';
import 'livros-comum.dart';
import 'livros-tema.dart';

/// `Bars`: label, bar against the biggest, the duration.
class Barras extends StatelessWidget {
  const Barras({super.key, required this.titulo, required this.barras});

  final String titulo;
  final List<Barra> barras;

  @override
  Widget build(BuildContext context) {
    final maior = barras.map((b) => b.segundos).fold<double>(1, math.max);
    return Cartao(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(titulo, style: estiloTitulo(context, 18)),
          const SizedBox(height: 12),
          for (final b in barras)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  SizedBox(width: 72, child: Text(b.rotulo, style: estiloPequeno(context))),
                  Expanded(child: BarraProgresso(valor: b.segundos / maior, altura: 10)),
                  const SizedBox(width: 12),
                  Text(b.texto, style: estiloMono(context, 12)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// `WeeklyPages`: 12 columns, the newest week last.
class PaginasPorSemana extends StatelessWidget {
  const PaginasPorSemana(this.semanas, {super.key});

  final List<Semana> semanas;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final maior = semanas.map((s) => s.paginas).fold<int>(1, math.max);
    return Cartao(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(child: Text('Páginas por semana', style: estiloTitulo(context, 18))),
              Text('páginas impressas', style: estiloMono(context, 12)),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 128,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final (i, s) in semanas.indexed) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      children: [
                        Text(s.paginas == 0 ? '' : '${s.paginas}', style: estiloMono(context, 9.5)),
                        const SizedBox(height: 4),
                        Expanded(
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: s.paginas == 0
                                ? const SizedBox()
                                : FractionallySizedBox(
                                    heightFactor: math.max(0.02, s.paginas / maior),
                                    widthFactor: 1,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(color: c.b(500), borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
                                    ),
                                  ),
                          ),
                        ),
                        Container(height: 1, color: c.s(200)),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              for (final (i, s) in semanas.indexed) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(child: Text(s.rotulo, textAlign: TextAlign.center, style: estiloMono(context, 9.5, cor: c.s(400)))),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// `GenreShelf`: genres as spines on a shelf, taller with more books.
class Estante extends StatelessWidget {
  const Estante(this.generos, {super.key});

  final List<Etiqueta> generos;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final maior = generos.map((g) => g.total).fold<int>(1, math.max);
    final cores = [
      (c.b(500), Colors.white),
      (c.b(300), c.s(900)),
      (c.s(300), c.s(900)),
      (c.b(200), c.s(900)),
      (c.b(400), Colors.white),
    ];
    const larguras = [56.0, 48.0, 64.0, 44.0, 52.0];
    return Column(
      children: [
        SizedBox(
          height: 192,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final (i, g) in generos.indexed) ...[
                if (i > 0) const SizedBox(width: 6),
                Container(
                  width: larguras[i % larguras.length],
                  height: 192 * (0.45 + 0.55 * g.total / maior),
                  padding: const EdgeInsets.only(top: 14, bottom: 6),
                  decoration: BoxDecoration(color: cores[i % cores.length].$1, borderRadius: const BorderRadius.vertical(top: Radius.circular(6))),
                  child: Column(
                    children: [
                      Expanded(
                        child: RotatedBox(
                          quarterTurns: 3,
                          child: Text(
                            g.nome,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: estiloTitulo(context, g.nome.length > 14 ? 12 : 14, forte: true).copyWith(color: cores[i % cores.length].$2),
                          ),
                        ),
                      ),
                      Text('${g.total}', style: estiloMono(context, 10.5, cor: cores[i % cores.length].$2.withValues(alpha: 0.8))),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        Container(
          height: 8,
          decoration: BoxDecoration(color: c.s(300), borderRadius: BorderRadius.circular(2), boxShadow: [BoxShadow(color: c.s(400), offset: const Offset(0, 2))]),
        ),
      ],
    );
  }
}

/// `MoodStickers`.
class AdesivosHumor extends StatelessWidget {
  const AdesivosHumor(this.humores, {super.key});

  final List<Etiqueta> humores;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: Wrap(spacing: 12, runSpacing: 16, children: [for (final h in humores) Adesivo(h, total: h.total)]),
  );
}

/// `Finished`: titles and dates, ten at a time.
class Terminados extends StatefulWidget {
  const Terminados(this.lista, {super.key});

  final List<Terminado> lista;

  @override
  State<Terminados> createState() => _TerminadosState();
}

class _TerminadosState extends State<Terminados> {
  int _mostrados = 10;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return Cartao(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Align(alignment: Alignment.centerLeft, child: Text('Terminados', style: estiloTitulo(context, 18))),
          ),
          for (final t in widget.lista.take(_mostrados))
            InkWell(
              onTap: () => abrirLivro(context, t.doc),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(border: Border(top: BorderSide(color: c.s(100)))),
                child: Row(
                  children: [
                    Expanded(child: Text(t.titulo, maxLines: 1, overflow: TextOverflow.ellipsis, style: estiloPequeno(context, tamanho: 14, peso: FontWeight.w500, cor: c.s(800)))),
                    const SizedBox(width: 12),
                    Text(t.data, style: estiloMono(context, 12)),
                  ],
                ),
              ),
            ),
          if (widget.lista.length > _mostrados)
            TextButton(
              onPressed: () => setState(() => _mostrados += 10),
              child: Text('Mostrar mais (${widget.lista.length - _mostrados})', style: TextStyle(color: c.b(600), fontWeight: FontWeight.w600)),
            ),
        ],
      ),
    );
  }
}
