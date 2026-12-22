// The Book page of Livros (made-up book).
import 'package:aupp/livros/livro-page.dart';
import 'package:aupp/livros/livros-api.dart';
import 'package:aupp/livros/livros-tema.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child) =>
    MaterialApp(theme: livrosTema(Brightness.light), home: child);

final _detalhe = LivroDetalhe.fromJson({
  'situacao': 'ok',
  'livro': {
    'doc': 'a',
    'titulo': 'Livro A',
    'autor': 'Autora Um',
    'percentual': 0.42,
    'status': 'lendo',
    'sincronizado_texto': 'há 3 h',
    'aparelho': 'Kindle',
    'nota': '4.1',
    'serie_texto': 'Série A, livro 1',
    'generos': ['Ficção', 'Ensaio'],
    'humores': [
      {'nome': 'reflective', 'emoji': '🪞'},
    ],
    'ritmo': {'nome': 'slow-paced', 'emoji': '🐢'},
    'avisos': [],
  },
  'estatisticas': [
    {'rotulo': 'Páginas impressas', 'valor': '40 de 300'},
    {'rotulo': 'Lendo há', 'valor': '11 dias'},
  ],
  'atividade': [],
  'grifos': [
    {'id': '1', 'doc': 'a', 'texto': 'Um trecho grifado', 'legenda': 'Cap. 1'},
  ],
  'sobre': 'Sobre o livro.',
  'proximo': {
    'serie': 'Série A',
    'titulo': 'Livro A2',
    'posicao': '2',
    'ano': 2027,
  },
});

/// Records each edit instead of calling the AUPP API.
class _Edicoes extends EdicoesLivros {
  final feitas = <String>[];
  @override
  Future<bool> status(String doc, String? status) async =>
      (feitas..add('status $doc $status')).isNotEmpty;
  @override
  Future<bool> info(
    String doc, {
    required String titulo,
    required String autor,
  }) async => (feitas..add('info $doc $titulo / $autor')).isNotEmpty;
  @override
  Future<bool> juntar(String doc, String em) async =>
      (feitas..add('juntar $doc em $em')).isNotEmpty;
  @override
  Future<bool> apagarGrifo(String doc, String id) async =>
      (feitas..add('apagar $doc $id')).isNotEmpty;
  @override
  Future<bool> notaGrifo(String doc, String id, String? nota) async =>
      (feitas..add('nota $doc $id $nota')).isNotEmpty;
  @override
  Future<List<LivroResumo>> outrosLivros(String doc) async => const [
    LivroResumo(doc: 'b', titulo: 'Livro sem título'),
  ];
}

void main() {
  testWidgets(
    'mostra o livro, os blocos, os detalhes, os grifos e o próximo da série',
    (tester) async {
      await tester.pumpWidget(
        _app(LivroPage(doc: 'a', carregar: (_) async => _detalhe)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Livro A'), findsWidgets);
      expect(find.text('Série A, livro 1'), findsOneWidget);
      expect(find.textContaining('Kindle'), findsOneWidget);
      expect(find.text('40 de 300'), findsOneWidget);
      expect(find.text('Ficção · Ensaio'), findsOneWidget);
      expect(find.text('Sobre o livro.'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Um trecho grifado'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Um trecho grifado'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Livro A2'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Próximo em Série A'), findsOneWidget);
    },
  );

  testWidgets('status muda pelo selo e a tela recarrega', (tester) async {
    final e = _Edicoes();
    var cargas = 0;
    await tester.pumpWidget(
      _app(
        LivroPage(
          doc: 'a',
          edicoes: e,
          carregar: (_) async {
            cargas++;
            return _detalhe;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lendo'));
    await tester.pumpAndSettle();
    expect(find.text('Automático'), findsOneWidget);
    await tester.tap(find.text('Abandonado').last);
    await tester.pumpAndSettle();
    expect(e.feitas, ['status a abandonado']);
    expect(cargas, 2);
  });

  testWidgets('editar detalhes manda título e autora', (tester) async {
    final e = _Edicoes();
    await tester.pumpWidget(
      _app(LivroPage(doc: 'a', edicoes: e, carregar: (_) async => _detalhe)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mais'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Editar detalhes'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Livro A'),
      'Livro Novo',
    );
    await tester.tap(find.text('Salvar'));
    await tester.pumpAndSettle();
    expect(e.feitas, ['info a Livro Novo / Autora Um']);
  });

  testWidgets('juntar um duplicado leva o outro livro para este', (
    tester,
  ) async {
    final e = _Edicoes();
    await tester.pumpWidget(
      _app(LivroPage(doc: 'a', edicoes: e, carregar: (_) async => _detalhe)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mais'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Juntar um duplicado'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Livro sem título').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Juntar'));
    await tester.pumpAndSettle();
    expect(e.feitas, ['juntar b em a']);
  });

  testWidgets('grifo: editar nota e apagar', (tester) async {
    final e = _Edicoes();
    await tester.pumpWidget(
      _app(LivroPage(doc: 'a', edicoes: e, carregar: (_) async => _detalhe)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byTooltip('Ações do grifo'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byTooltip('Ações do grifo'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ações do grifo'));
    await tester.pumpAndSettle();
    expect(find.text('Compartilhar'), findsOneWidget);
    await tester.tap(find.text('Escrever nota'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Minha nota');
    await tester.tap(find.text('Salvar'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('Ações do grifo'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ações do grifo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar').last);
    await tester.pumpAndSettle();
    expect(e.feitas, ['nota a 1 Minha nota', 'apagar a 1']);
  });

  testWidgets('livro que saiu da biblioteca', (tester) async {
    await tester.pumpWidget(
      _app(
        LivroPage(
          doc: 'x',
          carregar: (_) async => const LivroDetalhe(situacao: Situacao.ok),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Livro não encontrado'), findsOneWidget);
  });

  testWidgets('no celular nada estoura', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(LivroPage(doc: 'a', carregar: (_) async => _detalhe)),
    );
    await tester.pumpAndSettle();
    await tester.fling(
      find.byType(Scrollable).first,
      const Offset(0, -3000),
      3000,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
