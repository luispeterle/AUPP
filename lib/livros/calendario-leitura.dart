import 'package:flutter/material.dart';

import 'compartilhar-livros.dart';
import 'livros-api.dart';
import 'livros-comum.dart';
import 'livros-tema.dart';

const _escalas = [('mes', 'Mês'), ('trimestre', '3 meses'), ('ano', 'Ano')];
const _diasSemana = ['Seg', 'Ter', 'Qua', 'Qui', 'Sex', 'Sáb', 'Dom'];
const _meses = ['jan', 'fev', 'mar', 'abr', 'mai', 'jun', 'jul', 'ago', 'set', 'out', 'nov', 'dez'];

/// `ReadingCalendar`: a square per day, shaded against your usual day. The
/// month is a calendar; 3 months and the year are weekday strips (the year
/// in two halves, so the squares keep a readable size). Tapping a day picks
/// it ([onDia]); the picked one ([selecionado]) gets an outline.
class CalendarioLeitura extends StatelessWidget {
  const CalendarioLeitura({
    super.key,
    required this.calendario,
    required this.onEscala,
    required this.onVoltar,
    this.selecionado,
    this.onDia,
  });

  final Calendario calendario;
  final ValueChanged<String> onEscala;

  /// How many periods back (0 is the current one).
  final ValueChanged<int> onVoltar;

  /// "AAAA-MM-DD" of the day the card above shows.
  final String? selecionado;
  final ValueChanged<String>? onDia;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final cal = calendario;
    return Cartao(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Sobrancelha(cal.tituloMao),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Dias de leitura', style: estiloTitulo(context, 20)),
                    Text(cal.rotulo, style: estiloPequeno(context)),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Compartilhar dias de leitura',
                onPressed: () => abrirCompartilhar(
                  context,
                  FolhaCompartilhar(
                    titulo: 'Compartilhar dias de leitura',
                    chave: cal,
                    arquivo: 'Dias de leitura ${cal.rotulo}.png',
                    texto: [
                      if (cal.resumo.isNotEmpty) '${cal.resumo.first.valor} ${cal.resumo.first.rotulo}, ${cal.rotulo}.' else '${cal.rotulo}.',
                      'Registrado com o CrossPoint Sync.',
                    ].join(' '),
                    desenhar: () => imagemCalendario(cal),
                  ),
                ),
                icon: Icon(Icons.ios_share, size: 20, color: c.s(600)),
              ),
              IconButton(
                tooltip: 'Período anterior',
                onPressed: () => onVoltar(cal.voltar + 1),
                icon: Icon(Icons.chevron_left, color: c.s(600)),
              ),
              IconButton(
                tooltip: 'Período seguinte',
                onPressed: cal.voltar == 0 ? null : () => onVoltar(cal.voltar - 1),
                icon: Icon(Icons.chevron_right, color: c.s(600)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _Escalas(atual: cal.escala, onEscala: onEscala),
          const SizedBox(height: 16),
          _Escolha(
            selecionado: selecionado,
            onDia: onDia,
            child: cal.escala == 'mes'
                ? _Mes(cal.semanas)
                : cal.escala == 'ano'
                ? Column(
                    children: [
                      _Faixa(cal.semanas.take(26).toList()),
                      const SizedBox(height: 12),
                      _Faixa(cal.semanas.skip(26).toList()),
                    ],
                  )
                : _Faixa(cal.semanas),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 24,
            runSpacing: 8,
            children: [
              for (final r in cal.resumo)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r.valor, style: estiloTitulo(context, 20, forte: true)),
                    Text(r.rotulo, style: estiloPequeno(context)),
                  ],
                ),
            ],
          ),
          if (cal.humores.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(cal.humores.join(' · '), style: estiloPequeno(context)),
          ],
          const SizedBox(height: 12),
          const _Legenda(),
        ],
      ),
    );
  }
}

Color _tom(CoresLivros c, int nivel) => switch (nivel) {
  1 => c.b(200),
  2 => c.b(300),
  3 => c.b(400),
  4 => c.b(500),
  _ => c.s(100),
};

/// The picked day and what a tap does, for every square below.
class _Escolha extends InheritedWidget {
  const _Escolha({required this.selecionado, required this.onDia, required super.child});
  final String? selecionado;
  final ValueChanged<String>? onDia;

  static _Escolha? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_Escolha>();

  @override
  bool updateShouldNotify(_Escolha old) => old.selecionado != selecionado || old.onDia != onDia;
}

class _Quadrado extends StatelessWidget {
  const _Quadrado(this.celula, {this.redondo = 2});
  final Celula celula;
  final double redondo;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    if (celula.nivel < 0) return const AspectRatio(aspectRatio: 1);
    final escolha = _Escolha.of(context);
    final marcado = escolha?.selecionado == celula.dia;
    final dica = celula.nivel == 0
        ? 'sem leitura'
        : [
            if (celula.paginas > 0) '${celula.paginas.round()} páginas',
            if (celula.segundos case final s?) '${(s / 60).round()} min',
          ].join(' · ');
    final quadrado = AspectRatio(
      aspectRatio: 1,
      child: Container(
        decoration: BoxDecoration(
          color: _tom(c, celula.nivel),
          borderRadius: BorderRadius.circular(redondo),
          border: marcado
              ? Border.all(color: c.s(900), width: 1.5)
              : celula.semMedida
              ? Border.all(color: c.b(400))
              : null,
        ),
      ),
    );
    final onDia = escolha?.onDia;
    return Tooltip(
      message: '${_dataCurta(celula.dia)}: ${dica.isEmpty ? 'lido' : dica}',
      child: onDia == null
          ? quadrado
          : Semantics(
              button: true,
              selected: marcado,
              child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => onDia(celula.dia), child: quadrado),
            ),
    );
  }
}

String _dataCurta(String dia) {
  final p = dia.split('-');
  if (p.length != 3) return dia;
  return '${int.tryParse(p[2]) ?? p[2]} ${_meses[(int.tryParse(p[1]) ?? 1) - 1]}';
}

/// The month: weeks as rows under the weekday names.
class _Mes extends StatelessWidget {
  const _Mes(this.semanas);
  final List<List<Celula>> semanas;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Row(
        children: [
          for (final d in _diasSemana) Expanded(child: Text(d, textAlign: TextAlign.center, style: estiloMono(context, 10))),
        ],
      ),
      const SizedBox(height: 6),
      for (final s in semanas)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: [
              for (final (i, cel) in s.indexed) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(child: _Quadrado(cel, redondo: 4)),
              ],
            ],
          ),
        ),
    ],
  );
}

/// Weekday rows, weeks left to right, month names under the first week of
/// each month.
class _Faixa extends StatelessWidget {
  const _Faixa(this.semanas);
  final List<List<Celula>> semanas;

  @override
  Widget build(BuildContext context) {
    bool comecaMes(int i) => (int.tryParse(semanas[i].first.dia.split('-').last) ?? 99) <= 7;
    String rotuloMes(int i) {
      final d = semanas[i].first.dia.split('-');
      if (d.length != 3) return '';
      // The first week names its month only when the next one is not right beside it.
      final primeira = i == 0 && !comecaMes(1 % semanas.length) && !comecaMes(2 % semanas.length);
      return comecaMes(i) || primeira ? _meses[(int.tryParse(d[1]) ?? 1) - 1] : '';
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              const gap = 3.0;
              final lado = ((box.maxWidth - 28 - gap * (semanas.length - 1)) / semanas.length).clamp(4.0, 28.0);
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 28,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var r = 0; r < 7; r++)
                          SizedBox(height: lado + gap, child: Text(r.isEven ? _diasSemana[r] : '', style: estiloMono(context, 9))),
                      ],
                    ),
                  ),
                  for (final (i, s) in semanas.indexed)
                    Padding(
                      padding: EdgeInsets.only(left: i == 0 ? 0 : gap),
                      child: Column(
                        children: [
                          for (final cel in s) Padding(padding: const EdgeInsets.only(bottom: gap), child: SizedBox(width: lado, child: _Quadrado(cel))),
                          SizedBox(
                            width: lado,
                            height: 14,
                            child: OverflowBox(
                              maxWidth: 40,
                              maxHeight: 14,
                              alignment: Alignment.centerLeft,
                              child: Text(rotuloMes(i), style: estiloMono(context, 9)),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _Escalas extends StatelessWidget {
  const _Escalas({required this.atual, required this.onEscala});
  final String atual;
  final ValueChanged<String> onEscala;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: c.s(100), borderRadius: BorderRadius.circular(6)),
      child: Row(
        children: [
          for (final (id, nome) in _escalas)
            Expanded(
              child: GestureDetector(
                onTap: () => onEscala(id),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: id == atual ? (Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3A3531) : Colors.white) : Colors.transparent,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(nome, style: estiloPequeno(context, tamanho: 13, peso: FontWeight.w500, cor: id == atual ? c.s(900) : c.s(500))),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// `ShadeLegend`: less to more.
class _Legenda extends StatelessWidget {
  const _Legenda();

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Text('menos', style: estiloMono(context, 10)),
        for (var n = 0; n <= 4; n++)
          Container(width: 10, height: 10, margin: const EdgeInsets.only(left: 3), decoration: BoxDecoration(color: _tom(c, n), borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 4),
        Text('mais', style: estiloMono(context, 10)),
      ],
    );
  }
}
