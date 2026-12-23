// The Stats tab of Livros: Overview and Timeline (made-up numbers).
import 'package:aupp/livros/calendario-leitura.dart';
import 'package:aupp/livros/estatisticas-view.dart';
import 'package:aupp/livros/livros-api.dart';
import 'package:aupp/livros/livros-tema.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child) => MaterialApp(
  theme: livrosTema(Brightness.light),
  home: Scaffold(body: child),
);

Map<String, dynamic> _cal(String escala) => {
  'escala': escala,
  'voltar': 0,
  'rotulo': escala == 'mes' ? 'dezembro de 2026' : 'jan a dez 2026',
  'titulo_mao': escala == 'mes' ? 'Meu mês' : 'Meu último ano',
  'semanas': [
    for (var w = 0; w < (escala == 'ano' ? 52 : 5); w++)
      [
        for (var d = 0; d < 7; d++)
          {
            'dia': DateTime.utc(2026, 1, 5 + w * 7 + d).toIso8601String().substring(0, 10),
            'nivel': (w + d) % 5,
            'paginas': 3,
            'segundos': null,
            'sem_medida': false,
          },
      ],
  ],
  'resumo': [
    {'rotulo': 'dias de leitura', 'valor': '5'},
  ],
  'humores': [],
};

Estatisticas _est(String escala, {bool tempo = false}) =>
    Estatisticas.fromJson({
      'situacao': 'ok',
      'resumo': [
        {'rotulo': 'Páginas lidas', 'valor': '290'},
        {'rotulo': 'Livros terminados', 'valor': '2'},
        if (tempo) {'rotulo': 'Sequência atual', 'valor': '2 dias'},
      ],
      'terminados': [
        {'doc': 'c', 'titulo': 'Livro C', 'data': '2 dez 2026'},
      ],
      'humores': [
        {'nome': 'reflective', 'emoji': '🪞', 'total': 2},
      ],
      'ritmo': null,
      'generos': [
        {'nome': 'Ficção', 'total': 2},
      ],
      'calendario': _cal(escala),
      'hora_do_dia': tempo
          ? [
              {'rotulo': 'Manhã', 'segundos': 3600, 'texto': '1 h'},
            ]
          : null,
      'dia_da_semana': null,
      'aparelhos': [],
    });

/// The day card's answer for [dia] (null is today, 2026-12-22).
DiaDeLeitura _dia(String? dia) {
  final d = dia ?? '2026-12-22';
  final hoje = d == '2026-12-22';
  return DiaDeLeitura.fromJson({
    'situacao': 'ok',
    'dia': d,
    'rotulo': hoje ? 'Hoje' : 'dia $d',
    'data': 'data $d',
    'hoje': hoje,
    'anterior': '2026-12-21',
    'seguinte': hoje ? null : '2026-12-22',
    'tempo': '1 h 13 min',
    'paginas': 11,
    'livros': [
      if (hoje)
        {
          'doc': 'a',
          'titulo': 'Livro A',
          'tempo': '1 h 13 min',
          'paginas': 11,
          'trecho': '7% a 11%',
        },
      if (hoje) {'doc': null, 'titulo': 'Outras leituras', 'tempo': '15 min', 'paginas': 0},
    ],
  });
}

EstatisticasView _view({
  bool tempo = false,
  List<String>? pedidos,
  List<String?>? dias,
  Future<CardCompartilhar> Function(String, int)? compartilhar,
}) => EstatisticasView(
  carregar: (e, v) async {
    pedidos?.add('$e/$v');
    return _est(e, tempo: tempo);
  },
  carregarDia: (d) async {
    dias?.add(d);
    return _dia(d);
  },
  carregarCompartilhar: compartilhar,
);

const _card = CardCompartilhar(
  situacao: Situacao.ok,
  titulo: '2026 em livros',
  nome: '2026',
  numeros: [Bloco('páginas lidas', '60')],
);

void main() {
  testWidgets('compartilhar abre a folha com o período', (tester) async {
    final pedidos = <String>[];
    await tester.pumpWidget(
      _app(
        _view(
          compartilhar: (p, v) async {
            pedidos.add('$p/$v');
            return _card;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Compartilhar estatísticas'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Compartilhar estatísticas'), findsOneWidget);
    expect(find.text('2026'), findsOneWidget);
    await tester.tap(find.text('Semana'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(pedidos, ['ano/0', 'semana/0']);
  });

  testWidgets('o calendário se compartilha como imagem', (tester) async {
    await tester.pumpWidget(
      _app(_view()),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byTooltip('Compartilhar dias de leitura'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byTooltip('Compartilhar dias de leitura'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Compartilhar dias de leitura'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Compartilhar dias de leitura'), findsOneWidget);
  });

  testWidgets('visão geral sem tempo medido', (tester) async {
    await tester.pumpWidget(
      _app(_view()),
    );
    await tester.pumpAndSettle();
    expect(find.text('Como você lê'), findsOneWidget);
    expect(find.text('Resumo geral'), findsOneWidget);
    expect(find.text('290'), findsOneWidget);
    expect(find.text('Páginas por semana'), findsNothing);
    expect(find.textContaining('Meta'), findsNothing);
    expect(find.textContaining('meta'), findsNothing);
    expect(find.text('Sequência atual'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Dias de leitura'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Meu último ano'), findsOneWidget);
  });

  testWidgets('com tempo medido o resumo traz a sequência', (tester) async {
    await tester.pumpWidget(_app(_view(tempo: true)));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Sequência atual'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('2 dias'), findsOneWidget);
  });

  testWidgets('o dia vem no topo com os livros e o tempo de cada um', (tester) async {
    await tester.pumpWidget(_app(_view()));
    await tester.pumpAndSettle();
    expect(find.text('Hoje'), findsOneWidget);
    expect(find.text('1 h 13 min'), findsNWidgets(2));
    expect(find.text('11'), findsOneWidget);
    expect(find.text('Livro A'), findsWidgets);
    expect(find.text('11 páginas · 7% a 11%'), findsOneWidget);
    expect(find.textContaining('17:04'), findsNothing, reason: 'só o total do livro, sem a lista de sessões');
    // O tempo de livros fora da biblioteca fecha a soma do dia, sem página para abrir.
    final outras = tester.widget<InkWell>(find.ancestor(of: find.text('Outras leituras'), matching: find.byType(InkWell)).first);
    expect(outras.onTap, isNull);
    expect(find.text('15 min'), findsOneWidget);
    // Hoje já é o dia: sem o botão de voltar para hoje e sem dia seguinte.
    expect(find.widgetWithText(TextButton, 'Hoje'), findsNothing);
    final seguinte = tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.chevron_right).first);
    expect(seguinte.onPressed, isNull);
  });

  testWidgets('◀ volta um dia e Hoje volta para hoje', (tester) async {
    final dias = <String?>[];
    await tester.pumpWidget(_app(_view(dias: dias)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Dia anterior'));
    await tester.pumpAndSettle();
    expect(find.text('dia 2026-12-21'), findsOneWidget);
    expect(find.text('Nenhuma leitura neste dia'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Hoje'));
    await tester.pumpAndSettle();
    expect(dias, [null, '2026-12-21', null]);
    expect(find.text('Livro A'), findsWidgets);
  });

  testWidgets('tocar num dia do calendário mostra aquele dia no topo', (tester) async {
    final dias = <String?>[];
    await tester.pumpWidget(_app(_view(dias: dias)));
    await tester.pumpAndSettle();
    final lista = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('Mês'), 300, scrollable: lista);
    await tester.ensureVisible(find.text('Mês'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mês'));
    await tester.pumpAndSettle();
    final dia = find.byTooltip('7 jan: 3 páginas');
    await tester.ensureVisible(dia);
    await tester.pumpAndSettle();
    await tester.tap(dia);
    await tester.pumpAndSettle();
    expect(dias.last, '2026-01-07');
    // A tela sobe até o cartão, que mostra o dia tocado.
    expect(find.text('dia 2026-01-07'), findsOneWidget);
  });

  testWidgets('trocar a escala do calendário pede de novo com a escala', (
    tester,
  ) async {
    final pedidos = <String>[];
    await tester.pumpWidget(
      _app(
        EstatisticasView(
          carregar: (e, v) async {
            pedidos.add('$e/$v');
            return _est(e);
          },
          carregarDia: (d) async => _dia(d),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Mês'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byTooltip('Período anterior'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mês'));
    await tester.pumpAndSettle();
    expect(pedidos, ['ano/0', 'mes/0']);
    expect(find.text('Meu mês'), findsOneWidget);
    await tester.tap(find.byTooltip('Período anterior'));
    await tester.pumpAndSettle();
    expect(pedidos.last, 'mes/1');
  });

  testWidgets('linha do tempo pede a página seguinte', (tester) async {
    final paginas = <int>[];
    LinhaDoTempo linha(int p) => LinhaDoTempo(
      situacao: Situacao.ok,
      lendo: const [LivroResumo(doc: 'a', titulo: 'Livro A', percentual: 0.4)],
      dias: [
        DiaDaLinha('2026-12-${20 - p}', 'dia $p', [
          Evento('a', 'Livro A', 'Leu 8 páginas · 38% a 42%', null, false),
        ]),
      ],
      mais: p == 0,
    );
    await tester.pumpWidget(
      _app(
        EstatisticasView(
          carregar: (e, v) async => _est(e),
          carregarDia: (d) async => _dia(d),
          carregarLinha: (p) async {
            paginas.add(p);
            return linha(p);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Linha do tempo'));
    await tester.pumpAndSettle();
    expect(find.text('1 lendo'), findsOneWidget);
    expect(find.text('dia 0'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Ver dias anteriores'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Ver dias anteriores'));
    await tester.pumpAndSettle();
    expect(paginas, [0, 1]);
    expect(find.text('dia 1'), findsOneWidget);
    expect(find.text('Ver dias anteriores'), findsNothing);
  });

  testWidgets('no celular nada estoura, em todas as escalas', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(_view(tempo: true)),
    );
    await tester.pumpAndSettle();
    final lista = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('Mês'), 300, scrollable: lista);
    for (final escala in ['3 meses', 'Mês', 'Ano']) {
      await tester.ensureVisible(find.text(escala));
      await tester.pumpAndSettle();
      await tester.tap(find.text(escala));
      await tester.pumpAndSettle();
      final ex = tester.takeException();
      if (ex != null)
        debugPrint('ESCALA $escala: ${(ex as FlutterError).toStringDeep()}');
      expect(ex, isNull);
    }
    await tester.fling(lista, const Offset(0, -3000), 3000);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'faixa: a primeira semana só leva o mês se o próximo não vem logo',
    (tester) async {
      List<Celula> semana(DateTime seg) => [
        for (var d = 0; d < 7; d++)
          Celula(
            dia: seg.add(Duration(days: d)).toIso8601String().substring(0, 10),
            nivel: 0,
          ),
      ];
      Calendario cal(DateTime inicio) => Calendario(
        escala: 'trimestre',
        voltar: 0,
        rotulo: '',
        tituloMao: '',
        resumo: const [],
        humores: const [],
        semanas: [
          for (var w = 0; w < 13; w++)
            semana(inicio.add(Duration(days: 7 * w))),
        ],
      );
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: CalendarioLeitura(
              calendario: cal(DateTime(2025, 12, 22)),
              onEscala: (_) {},
              onVoltar: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('dez'), findsNothing);
      expect(find.text('jan'), findsOneWidget);
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: CalendarioLeitura(
              calendario: cal(DateTime(2025, 12, 1)),
              onEscala: (_) {},
              onVoltar: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('dez'), findsOneWidget);
    },
  );
}
