// The tags of a record typed by hand follow what it is: paper money is
// "Manual" and "Dinheiro" and nothing else; only "Estimativa", "Fora do
// orçamento" and an estimate's way to pay and bank can change.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:aupp/components/tag_chip.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/recurrent-record-pattern.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/records/edit-record-page.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import 'helpers/test_database.dart';

final _category = Category(
  'Mercado',
  color: Colors.green,
  categoryType: CategoryType.expense,
);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    await initializeDateFormatting('en_US', null);
  });

  late int papelId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'amountInputKeyboardType': 0,
      PreferencesKeys.cashWallet: 'Dinheiro em Papel',
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    ServiceConfig.currencyLocale = const Locale('en', 'US');
    ServiceConfig.currencyNumberFormat = null;
    ServiceConfig.currencyNumberFormatWithoutGrouping = null;
    await TestDatabaseHelper.setupTestDatabase();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> addWallets(WidgetTester tester) async {
    await tester.runAsync(() async {
      final db = ServiceConfig.database;
      await db.addCategory(_category);
      papelId = await db.addWallet(Wallet('Dinheiro em Papel', sortOrder: 1));
    });
  }

  Future<void> open(WidgetTester tester, {Record? record}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: EditRecordPage(
          passedCategory: record == null ? _category : null,
          passedRecord: record,
        ),
      ),
    );
    await settle(tester);
  }

  /// Tags shown as chips: (label, can be tapped).
  Map<String, bool> chips(WidgetTester tester) => {
    for (final c in tester.widgetList<TagChip>(find.byType(TagChip)))
      c.labelText: c.onSelected != null,
  };

  /// Taps the chip [label] (the selected one when [selected]).
  Future<void> tapChip(
    WidgetTester tester,
    String label, {
    bool selected = false,
  }) async {
    final chip = find.byWidgetPredicate(
      (w) => w is TagChip && w.labelText == label && w.isSelected == selected,
    );
    await tester.ensureVisible(chip);
    await tester.pump();
    await tester.tap(chip);
    await tester.pump();
  }

  Future<Record> stored(WidgetTester tester, int id) async {
    late Record? r;
    await tester.runAsync(() async {
      r = await ServiceConfig.database.getRecordById(id);
    });
    return r!;
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    await settle(tester);
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
  }

  testWidgets('a new record is paper money, suggesting only two tags', (
    tester,
  ) async {
    await addWallets(tester);
    await open(tester);
    expect(chips(tester), {
      'Manual': false,
      'Dinheiro': false,
      'Estimativa': true,
      'Fora do orçamento': true,
    });
    expect(find.text('+'), findsNothing);
    expect(find.text('Não considerar no orçamento'), findsNothing);
  });

  testWidgets('an estimate takes one way to pay, and back it is cash', (
    tester,
  ) async {
    await addWallets(tester);
    // A bank the user has (it is on a record).
    await tester.runAsync(() async {
      await ServiceConfig.database.addRecord(
        Record(-5, 'Café', _category, DateTime.utc(2026, 1, 5), tags: {'C6'}),
      );
    });
    await open(tester);
    await tapChip(tester, 'Estimativa');
    expect(chips(tester).keys, containsAll(['Pix', 'Crédito', 'C6']));
    expect(chips(tester).keys, isNot(contains('Transferência')));
    // Paper money is a way to pay too, offered but not picked.
    expect(chips(tester)['Dinheiro'], isTrue);
    // Only the user's banks, not the whole catalogue.
    expect(chips(tester).keys, isNot(contains('Itaú')));

    await tapChip(tester, 'Pix');
    await tapChip(tester, 'Crédito');
    final shown = chips(tester);
    expect(shown['Crédito'], isTrue);
    // Pix went back to the suggestions: one way to pay at a time.
    final selected = tester
        .widgetList<TagChip>(find.byType(TagChip))
        .where((c) => c.isSelected)
        .map((c) => c.labelText);
    expect(selected, containsAll(['Estimativa', 'Crédito']));
    expect(selected, isNot(contains('Pix')));

    // Taken off, it is paper money again.
    await tapChip(tester, 'Estimativa', selected: true);
    final again = tester
        .widgetList<TagChip>(find.byType(TagChip))
        .where((c) => c.isSelected)
        .map((c) => c.labelText)
        .toSet();
    expect(again, {'Manual', 'Dinheiro'});
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
  });

  Future<List<RecurrentRecordPattern>> patterns(WidgetTester tester) async {
    late List<RecurrentRecordPattern> all;
    await tester.runAsync(() async {
      all = await ServiceConfig.database.getRecurrentRecordPatterns();
    });
    return all;
  }

  testWidgets('an estimate paid in paper money leaves the paper money wallet, '
      'even today', (tester) async {
    await addWallets(tester);
    await tester.runAsync(() async {
      await ServiceConfig.database.addRecord(
        Record(-5, 'Café', _category, DateTime.utc(2026, 1, 5), tags: {'C6'}),
      );
    });
    await open(tester);
    await tapChip(tester, 'Estimativa');
    await tapChip(tester, 'C6');
    await tapChip(tester, 'Dinheiro');
    // Paper money has no bank: the bank goes, and none is offered.
    expect(chips(tester).keys, isNot(contains('C6')));
    expect(find.text('Dinheiro em Papel'), findsWidgets);

    await tester.enterText(find.byType(TextFormField).first, '40');
    await save(tester);
    final saved = await patterns(tester);
    expect(saved, hasLength(1));
    expect(saved.single.walletId, papelId);
    expect(saved.single.tags, {'Estimativa', 'Dinheiro'});
  });

  testWidgets('paper money turned estimate stays paper money, once', (
    tester,
  ) async {
    await addWallets(tester);
    late int id;
    await tester.runAsync(() async {
      id = await ServiceConfig.database.addRecord(
        Record(
          -1000,
          'Contas de janeiro',
          _category,
          DateTime.now().toUtc(),
          walletId: papelId,
          tags: {'Manual', 'Dinheiro'},
        ),
      );
    });
    await open(tester, record: await stored(tester, id));
    await tapChip(tester, 'Estimativa');
    await save(tester);

    final saved = await patterns(tester);
    expect(saved, hasLength(1));
    expect(saved.single.walletId, papelId);
    expect(saved.single.tags, {'Estimativa', 'Dinheiro'});
    late Record? gone;
    await tester.runAsync(() async {
      gone = await ServiceConfig.database.getRecordById(id);
    });
    expect(gone, isNull);
  });

  testWidgets('a hand record with other tags is saved as paper money', (
    tester,
  ) async {
    await addWallets(tester);
    late int id;
    await tester.runAsync(() async {
      id = await ServiceConfig.database.addRecord(
        Record(
          -30,
          'Feira',
          _category,
          DateTime.utc(2026, 3, 10, 15),
          walletId: papelId,
          tags: {'Manual', 'Crédito', 'Nubank', 'Fora do orçamento'},
        ),
      );
    });
    await open(tester, record: await stored(tester, id));
    await save(tester);
    expect((await stored(tester, id)).tags, {
      'Manual',
      'Dinheiro',
      'Fora do orçamento',
    });
  });

  testWidgets('the old spreadsheet history keeps its tags', (tester) async {
    await addWallets(tester);
    late int id;
    await tester.runAsync(() async {
      id = await ServiceConfig.database.addRecord(
        Record(
          -80,
          'Mercado',
          _category,
          DateTime.utc(2024, 5, 3, 15),
          walletId: 1,
          tags: {'Manual', 'Planilha', 'Crédito'},
        ),
      );
    });
    await open(tester, record: await stored(tester, id));
    expect(chips(tester), {
      'Crédito': false,
      'Manual': false,
      'Planilha': false,
      'Fora do orçamento': true,
    });
    await save(tester);
    expect((await stored(tester, id)).tags, {'Manual', 'Planilha', 'Crédito'});
  });
}
