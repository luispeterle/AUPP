// The Orçamento on the Início and on its tab: no title, the "Ajustar" at the
// right of the line with the 100% (made-up numbers).
import 'package:aupp/budget_plan/budget-plan-groups.dart';
import 'package:aupp/budget_plan/budget-plan-service.dart';
import 'package:aupp/budget_plan/budget-plan.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await initializeDateFormatting('pt_BR', null);
    ServiceConfig.currencyLocale = const Locale('pt', 'BR');
  });

  testWidgets('o Ajustar fica na linha da receita', (t) async {
    var ajustou = false;
    final snap = BudgetPlanSnapshot(
      plan: BudgetPlan(),
      usage: BudgetPlanUsage(
        realIncome: 1000,
        estimatedIncome: 0,
        used: const {},
        outside: 0,
        unassigned: 0,
      ),
      categories: const [],
      wallets: const [],
      defaultWalletId: null,
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BudgetPlanGroups(
              snap: snap,
              from: DateTime(2026, 12),
              to: DateTime(2026, 12, 31),
              acao: TextButton(
                onPressed: () => ajustou = true,
                child: const Text('Ajustar'),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Ajustar'), findsOneWidget);
    final linha = t.getCenter(find.textContaining('100% =')).dy;
    expect((t.getCenter(find.text('Ajustar')).dy - linha).abs(), lessThan(12));
    await t.tap(find.text('Ajustar'));
    expect(ajustou, isTrue);
  });
}
