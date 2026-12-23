// The Livros card on the Início (made-up book).
import 'package:aupp/familia/familia-secao.dart';
import 'package:aupp/livros/livros-api.dart';
import 'package:aupp/livros/livros-card.dart';
import 'package:aupp/livros/livros-page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  testWidgets('mostra o livro, o % e a linha', (tester) async {
    const dados = CardLivros(
      livro: LivroResumo(
        doc: 'a',
        titulo: 'Livro A',
        autor: 'Autora Um',
        percentual: 0.54,
        status: 'lendo',
      ),
      faltam: 'faltam 240 páginas · ~7 dias',
      linha: '🔥 6 dias · 22 páginas hoje · 4 em 2026',
    );
    await tester.pumpWidget(_app(const LivrosCard(dados: dados)));
    expect(
      find.text('Livros'),
      findsNothing,
      reason: 'o Início não leva o título da seção',
    );
    expect(
      find.text('Livro A'),
      findsNWidgets(2),
      reason: 'o título e a capa sem imagem',
    );
    expect(find.text('Autora Um'), findsNWidgets(2));
    expect(find.text('54%'), findsOneWidget);
    expect(find.text('faltam 240 páginas · ~7 dias'), findsOneWidget);
    expect(find.text('🔥 6 dias · 22 páginas hoje · 4 em 2026'), findsOneWidget);
  });

  testWidgets('sem livro em leitura mostra só a linha', (tester) async {
    const dados = CardLivros(linha: '🔥 2 dias');
    await tester.pumpWidget(_app(const LivrosCard(dados: dados)));
    expect(find.text('🔥 2 dias'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('seção sem título não desenha a linha do título', (tester) async {
    await tester.pumpWidget(_app(const FamiliaSecao(child: Text('conteúdo'))));
    expect(find.text('conteúdo'), findsOneWidget);
    expect(find.byType(InkWell), findsNothing);
    final altura = tester.getSize(find.byType(FamiliaSecao)).height;
    expect(altura, lessThan(40), reason: 'sem os 32 px do título');
  });

  testWidgets(
    'a tela de Livros abre por cima de tudo, cobrindo a barra do app',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            bottomNavigationBar: const Text('BARRA DO APP'),
            // Each tab of the app has its own navigator.
            body: Navigator(
              onGenerateRoute: (_) => MaterialPageRoute(
                builder: (ctx) => Center(
                  child: TextButton(
                    onPressed: () => abrirLivros(ctx),
                    child: const Text('abrir'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();
      expect(find.byType(LivrosPage), findsOneWidget);
      expect(find.text('BARRA DO APP').hitTestable(), findsNothing);
    },
  );
}
