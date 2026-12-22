// The Book page of Livros, only to read (made-up book).
import 'package:aupp/livros/livro-page.dart';
import 'package:aupp/livros/livros-api.dart';
import 'package:aupp/livros/livros-tema.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child) => MaterialApp(theme: livrosTema(Brightness.light), home: child);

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
  'proximo': {'serie': 'Série A', 'titulo': 'Livro A2', 'posicao': '2', 'ano': 2027},
});

void main() {
  testWidgets('mostra o livro, os blocos, os detalhes, os grifos e o próximo da série', (tester) async {
    await tester.pumpWidget(_app(LivroPage(doc: 'a', carregar: (_) async => _detalhe)));
    await tester.pumpAndSettle();
    expect(find.text('Livro A'), findsWidgets);
    expect(find.text('Série A, livro 1'), findsOneWidget);
    expect(find.textContaining('Kindle'), findsOneWidget);
    expect(find.text('40 de 300'), findsOneWidget);
    expect(find.text('Ficção · Ensaio'), findsOneWidget);
    expect(find.text('Sobre o livro.'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Um trecho grifado'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Um trecho grifado'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Livro A2'), -200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Próximo em Série A'), findsOneWidget);
  });

  testWidgets('nenhum botão de editar', (tester) async {
    await tester.pumpWidget(_app(LivroPage(doc: 'a', carregar: (_) async => _detalhe)));
    await tester.pumpAndSettle();
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(PopupMenuButton), findsNothing);
    expect(find.byIcon(Icons.edit), findsNothing);
  });

  testWidgets('livro que saiu da biblioteca', (tester) async {
    await tester.pumpWidget(_app(LivroPage(doc: 'x', carregar: (_) async => const LivroDetalhe(situacao: Situacao.ok))));
    await tester.pumpAndSettle();
    expect(find.text('Livro não encontrado'), findsOneWidget);
  });

  testWidgets('no celular nada estoura', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(LivroPage(doc: 'a', carregar: (_) async => _detalhe)));
    await tester.pumpAndSettle();
    await tester.fling(find.byType(Scrollable).first, const Offset(0, -3000), 3000);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
