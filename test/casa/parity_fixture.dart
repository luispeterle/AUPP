// Invented data for the parity test: wallets, categories (with parents, of
// both kinds), 300 records over 14 months (tags, transfers, round values,
// no title, Dinzo ids) and recurrent patterns. The same calls on any
// database give the same rows.
import 'dart:math';

import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/recurrent-period.dart';
import 'package:aupp/models/recurrent-record-pattern.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/services/database/database-interface.dart';

/// The first day of the data, in UTC.
final fixtureStart = DateTime.utc(2025, 10, 1, 12);

final _expense = [
  Category('Casa', iconCodePoint: 1, categoryType: CategoryType.expense),
  Category(
    'Aluguel',
    iconCodePoint: 2,
    categoryType: CategoryType.expense,
    parentName: 'Casa',
  ),
  Category(
    'Mercado',
    iconCodePoint: 3,
    categoryType: CategoryType.expense,
    iconEmoji: '🛒',
  ),
  Category(
    'Feira',
    iconCodePoint: 4,
    categoryType: CategoryType.expense,
    parentName: 'Mercado',
  ),
  Category('Lazer', iconCodePoint: 5, categoryType: CategoryType.expense),
  Category(
    'Bar',
    iconCodePoint: 6,
    categoryType: CategoryType.expense,
    parentName: 'Lazer',
  ),
  Category('Transporte', iconCodePoint: 7, categoryType: CategoryType.expense),
  Category(
    'Pedágio',
    iconCodePoint: 8,
    categoryType: CategoryType.expense,
    parentName: 'Transporte',
  ),
];

final _income = [
  Category('Salário', iconCodePoint: 9, categoryType: CategoryType.income),
  Category('Juros', iconCodePoint: 10, categoryType: CategoryType.income),
  Category('Reembolso', iconCodePoint: 11, categoryType: CategoryType.income),
  Category('Mercado', iconCodePoint: 12, categoryType: CategoryType.income),
];

const _tags = ['casa', 'viagem', 'trabalho', 'presente', 'saude', 'carro'];

/// Fills [db]; returns the wallet ids, in the order created.
Future<List<int>> fillFixture(DatabaseInterface db) async {
  final rnd = Random(42);
  final wallets = <int>[
    await db.addWallet(
      Wallet(
        'Corrente',
        iconCodePoint: 1,
        initialAmount: 1500.0,
        isDefault: true,
        isPredefined: true,
      ),
    ),
    await db.addWallet(
      Wallet('Reserva', iconCodePoint: 2, initialAmount: 0.0, sortOrder: 1),
    ),
    await db.addWallet(
      Wallet(
        'Investir',
        iconCodePoint: 3,
        kind: WalletKind.toInvest,
        sortOrder: 2,
      ),
    ),
    await db.addWallet(
      Wallet(
        'Antiga',
        iconCodePoint: 4,
        initialAmount: 33.3,
        isArchived: true,
        sortOrder: 3,
      ),
    ),
  ];
  // A new database already has some.
  for (final c in [..._expense, ..._income]) {
    if (await db.getCategory(c.name!, c.categoryType!) == null)
      await db.addCategory(c);
  }
  Record make(int i) {
    final income = rnd.nextInt(6) == 0;
    final category = income
        ? _income[rnd.nextInt(_income.length)]
        : _expense[rnd.nextInt(_expense.length)];
    final round = rnd.nextInt(4) == 0;
    final value = round
        ? (rnd.nextInt(20) + 1) * 50.0
        : (rnd.nextInt(90000) + 1) / 100;
    final when = fixtureStart.add(Duration(hours: i * 34 + rnd.nextInt(30)));
    final transfer = !income && rnd.nextInt(10) == 0;
    final dinzo = rnd.nextInt(3) == 0;
    return Record(
      income ? value : -value,
      rnd.nextInt(12) == 0 ? null : '${category.name} $i',
      category,
      when,
      timeZoneName: 'America/Sao_Paulo',
      walletId: wallets[rnd.nextInt(3)],
      transferWalletId: transfer ? wallets[1] : null,
      description: rnd.nextInt(5) == 0 ? 'nota $i' : null,
      tags: {
        for (var t = 0; t < rnd.nextInt(3); t++)
          _tags[rnd.nextInt(_tags.length)],
      },
      dinzoId: dinzo ? 'tx-$i' : null,
      dinzoSnapshot: dinzo ? '{"v":$i}' : null,
    );
  }

  // One by one and in batches, as the app does both.
  for (var i = 0; i < 100; i++) {
    await db.addRecord(make(i));
  }
  await db.addRecordsInBatch([for (var i = 100; i < 200; i++) make(i)]);
  await db.addRecordsInBatchNoDuplicateCheck([
    for (var i = 200; i < 300; i++) make(i),
  ]);
  final rent = _expense[1];
  final salary = _income[0];
  final patterns = [
    RecurrentRecordPattern(
      -1200.0,
      'Aluguel',
      rent,
      fixtureStart,
      RecurrentPeriod.EveryMonth,
      id: 'p-aluguel',
      walletId: wallets[0],
      tags: {'casa'},
    ),
    RecurrentRecordPattern(
      5000.0,
      'Salário',
      salary,
      fixtureStart,
      RecurrentPeriod.EveryMonth,
      id: 'p-salario',
      walletId: wallets[0],
    ),
    RecurrentRecordPattern(
      -30.0,
      null,
      _expense[4],
      fixtureStart,
      RecurrentPeriod.EveryWeek,
      id: 'p-semana',
      walletId: wallets[1],
    ),
    RecurrentRecordPattern(
      -500.0,
      'Guardar',
      _expense[0],
      fixtureStart,
      RecurrentPeriod.EveryMonth,
      id: 'p-guardar',
      walletId: wallets[0],
      transferWalletId: wallets[1],
    ),
    RecurrentRecordPattern(
      -99.9,
      'Curso',
      _expense[4],
      fixtureStart,
      RecurrentPeriod.EveryMonth,
      id: 'p-curso',
      walletId: wallets[0],
      utcEndDate: fixtureStart.add(const Duration(days: 200)),
    ),
  ];
  for (final p in patterns) {
    await db.addRecurrentRecordPattern(p);
  }
  // Records generated by a pattern, to delete the future ones later.
  for (var m = 0; m < 14; m++) {
    await db.addRecord(
      Record(
        -1200.0,
        'Aluguel',
        rent,
        DateTime.utc(2025, 10 + m, 5, 12),
        timeZoneName: 'America/Sao_Paulo',
        walletId: wallets[0],
        recurrencePatternId: 'p-aluguel',
        tags: {'casa'},
      ),
    );
  }
  return wallets;
}
