// The Library and Clippings tabs of the Livros screen (made-up books).
import 'package:aupp/livros/biblioteca-view.dart';
import 'package:aupp/livros/grifos-view.dart';
import 'package:aupp/livros/livros-api.dart';
import 'package:aupp/livros/livros-comum.dart';
import 'package:aupp/livros/livros-tema.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child) => MaterialApp(
  theme: livrosTema(Brightness.light),
  home: Scaffold(body: child),
);

const _a = LivroResumo(
  doc: 'a',
  titulo: 'Livro A',
  autor: 'Autora Um',
  percentual: 0.42,
  status: 'lendo',
  sincronizadoTexto: 'há 3 h',
);
const _c = LivroResumo(
  doc: 'c',
  titulo: 'Livro C',
  autor: 'Autor Dois',
  percentual: 1,
  status: 'terminado',
);

Biblioteca _bib() => const Biblioteca(
  situacao: Situacao.ok,
  saudacao: 'Bom dia',
  resumo: [
    Bloco('lendo', '1'),
    Bloco('páginas lidas', '290'),
    Bloco('terminados', '1'),
  ],
  abas: [
    Aba(id: 'lendo', nome: 'Lendo', total: 1, livros: [_a]),
    Aba(id: 'pausado', nome: 'Pausados', total: 0, livros: []),
    Aba(id: 'terminado', nome: 'Terminados', total: 1, livros: [_c]),
    Aba(id: 'abandonado', nome: 'Abandonados', total: 0, livros: []),
  ],
  vazia: false,
);

void main() {
  testWidgets(
    'biblioteca: saudação, resumo, abas com contagem e cartão de continuar lendo',
    (tester) async {
      await tester.pumpWidget(
        _app(BibliotecaView(carregar: () async => _bib())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Bom dia'), findsOneWidget);
      expect(find.text('Sua biblioteca'), findsOneWidget);
      expect(find.text('290'), findsOneWidget);
      expect(find.text('Lendo'), findsOneWidget);
      expect(find.text('Terminados'), findsOneWidget);
      expect(find.text('Continuar lendo'), findsOneWidget);
      expect(find.text('42%'), findsOneWidget);
      expect(find.text('há 3 h'), findsOneWidget);
    },
  );

  testWidgets('biblioteca: trocar de aba e aba vazia', (tester) async {
    await tester.pumpWidget(_app(BibliotecaView(carregar: () async => _bib())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Terminados'));
    await tester.pumpAndSettle();
    expect(find.text('Continuar lendo'), findsNothing);
    expect(find.text('Autor Dois'), findsWidgets);
    await tester.tap(find.text('Pausados'));
    await tester.pumpAndSettle();
    expect(find.text('Nenhum livro pausado'), findsOneWidget);
  });

  testWidgets('biblioteca: sem conta no sync', (tester) async {
    await tester.pumpWidget(
      _app(
        BibliotecaView(
          carregar: () async => const Biblioteca(situacao: Situacao.semConta),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Sem conta no sync'), findsOneWidget);
  });

  testWidgets('grifos: o do dia no topo e agrupados por livro', (tester) async {
    const g = Grifos(
      situacao: Situacao.ok,
      doDia: Grifo(id: '1', doc: 'a', texto: 'Trecho do dia', livro: _a),
      livros: [
        GrifosDoLivro(_a, [
          Grifo(id: '1', doc: 'a', texto: 'Trecho do dia', legenda: 'Cap. 1'),
          Grifo(id: '3', doc: 'a', texto: 'Outro trecho', nota: 'minha nota'),
        ]),
        GrifosDoLivro(_c, [Grifo(id: '2', doc: 'c', texto: 'Trecho do C')]),
      ],
    );
    await tester.pumpWidget(_app(GrifosView(carregar: () async => g)));
    await tester.pumpAndSettle();
    expect(find.text('Grifo do dia'), findsOneWidget);
    expect(find.text('Trecho do dia'), findsNWidgets(2));
    expect(find.text('minha nota'), findsOneWidget);
    expect(find.text('Cap. 1'), findsOneWidget);
    expect(
      find.byTooltip('Ações do grifo'),
      findsWidgets,
      reason: 'cada grifo da lista tem compartilhar, nota e apagar',
    );
    await tester.enterText(find.byType(TextField), 'outro');
    await tester.pumpAndSettle();
    expect(find.text('Trecho do C'), findsNothing);
    expect(find.text('Outro trecho'), findsOneWidget);
  });

  testWidgets('grifos: vazio', (tester) async {
    await tester.pumpWidget(
      _app(
        GrifosView(carregar: () async => const Grifos(situacao: Situacao.ok)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Nenhum grifo ainda'), findsOneWidget);
  });

  testWidgets('no celular nada estoura', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(BibliotecaView(carregar: () async => _bib())));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Terminados'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('capa sem imagem pequena é a grande em miniatura, sem estourar', (
    tester,
  ) async {
    const longo = LivroResumo(
      doc: 'z',
      titulo: 'Fahrenheit 451 (Português) edição comemorativa',
      autor: 'Ray Bradbury e Outros Autores',
    );
    for (final w in [32.0, 44.0, 56.0, 112.0]) {
      await tester.pumpWidget(
        _app(
          Center(
            child: Capa(livro: longo, largura: w),
          ),
        ),
      );
      expect(tester.takeException(), isNull, reason: 'largura $w');
      expect(tester.getSize(find.byType(Capa)), Size(w, w * 1.5));
    }
  });
}
