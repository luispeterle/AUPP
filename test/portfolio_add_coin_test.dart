import 'package:aupp/investments/asset-lots-view.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/investments/asset-lots.dart';
import 'package:aupp/investments/portfolio-tab.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    SpacePrefs.inMemoryForTesting();
    ServiceConfig.currencyLocale = const Locale('pt', 'BR');
    ServiceConfig.currencyNumberFormat = null;
    ServiceConfig.currencyNumberFormatWithoutGrouping = null;
  });

  // The list builds the crypto cards only once scrolled to them: adding a
  // purchase never waits for them.
  testWidgets('Compra de cripto asks the coin from the top of the page', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PortfolioTab(
            context: PortfolioContext(
              loaded: true,
              assets: const [],
              targets: const {},
              quotes: const {},
              stockResults: const {},
              dollar: null,
              wealth: 0,
              abroadPriceOn: (_, _) => null,
              pill: (_) => const SizedBox(),
              onAddAbroad: () {},
              onOpenLots: (_) {},
              onRemove: (_) {},
            ),
            snapshot: null,
            onRefresh: () async {},
            // The positions' list, FGC, IR...: long, as on a real portfolio.
            brazilExtras: (_) => const [SizedBox(height: 3000)],
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Adicionar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compra de cripto'));
    await tester.pumpAndSettle();

    expect(find.text('Moeda'), findsOneWidget);

    // The coin opens on its new purchase: what was paid and the entry of
    // the statement, both optional.
    await tester.tap(find.textContaining('(BTC)'));
    await tester.pumpAndSettle();
    expect(find.text('Quantidade'), findsOneWidget);
    expect(find.text('Total pago em R\$ (opcional)'), findsOneWidget);
    expect(find.text('Vincular a um lançamento'), findsOneWidget);
  });

  testWidgets('the purchases show the average price', (tester) async {
    await AssetLots.save('VOO', [
      AssetLot(day: DateTime(2026, 1, 5), quantity: 2, cost: 2000),
      AssetLot(day: DateTime(2026, 3, 5), quantity: 2, cost: 3000),
      // A sale leaves the average as it was.
      AssetLot(day: DateTime(2026, 6, 5), quantity: -1, cost: -1400),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: AssetLotsPage(asset: 'VOO', title: 'VOO', priceOn: (_) => null),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Preço médio 1.250,00'), findsOneWidget);
  });
}
