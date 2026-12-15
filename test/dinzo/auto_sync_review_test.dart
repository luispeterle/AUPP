// What stops the automatic sync for the user to look at.
import 'package:flutter_test/flutter_test.dart';
import 'package:aupp/dinzo/dinzo-auto-sync.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-engine.dart';
import 'package:aupp/models/record.dart';

void main() {
  final record = Record(
    489.29,
    'Resgate para o C6',
    null,
    DateTime.utc(2026, 11, 19, 12),
  )..dinzoId = 'tx';
  final tx = DinzoTransaction(
    id: 'tx',
    date: '2026-11-19',
    type: 'CREDIT',
    amount: 489.29,
    description: 'CDB C6 LIM. GARANT.',
    accountId: 'c6',
  );

  test('a record the app now skips by its own rule goes without asking', () {
    final plan = DinzoSyncPlan([
      DinzoPlanItem(
        kind: DinzoPlanKind.remove,
        transaction: tx,
        existing: record,
        skipReason: DinzoSkipReason.investment,
      ),
    ]);
    expect(DinzoAutoSync.reviewReasons(plan), isEmpty);
  });

  test('a transaction gone from the Dinzo is asked', () {
    final plan = DinzoSyncPlan([
      DinzoPlanItem(kind: DinzoPlanKind.remove, existing: record),
    ]);
    expect(DinzoAutoSync.reviewReasons(plan), ['1 removido na Dinzo']);
  });

  test('a record edited here is asked, whatever the reason', () {
    final plan = DinzoSyncPlan([
      DinzoPlanItem(
        kind: DinzoPlanKind.remove,
        transaction: tx,
        existing: record,
        skipReason: DinzoSkipReason.investment,
        selected: false,
      ),
    ]);
    expect(DinzoAutoSync.reviewReasons(plan), isNotEmpty);
  });

  group('without review', _withoutReviewTests);
}

void _withoutReviewTests() {
  final gone = Record(-500, 'Aporte', null, DateTime.utc(2026, 12, 9, 12))
    ..dinzoId = 'okx';
  final pix = DinzoTransaction(
    id: 'pix',
    date: '2026-12-15',
    type: 'DEBIT',
    amount: 194,
    description: 'Pix SAFE2PAY',
    accountId: 'pj',
  );
  DinzoSnapshot snapshot({String? category}) => DinzoSnapshot(
    title: 'SAFE2PAY',
    value: -194,
    date: '2026-12-15',
    categoryName: category,
    walletId: 1,
    tags: const [],
  );
  DinzoPlanItem create({String? category = 'Serviços'}) => DinzoPlanItem(
    kind: DinzoPlanKind.create,
    transaction: pix,
    source: snapshot(category: category),
    desired: snapshot(category: category),
  );

  test('what needs no review is applied', () {
    final ready = create();
    final plan = DinzoSyncPlan([
      ready,
      DinzoPlanItem(kind: DinzoPlanKind.remove, existing: gone),
    ]);
    expect(plan.withoutReview().items, [ready]);
  });

  test('a conflict is left for the user, untouched', () {
    final plan = DinzoSyncPlan([
      DinzoPlanItem(
        kind: DinzoPlanKind.conflict,
        transaction: pix,
        existing: gone,
        desired: snapshot(category: 'Serviços'),
      ),
    ]);
    expect(plan.withoutReview().items, isEmpty);
  });

  test('a new one without category waits', () {
    final plan = DinzoSyncPlan([create(category: null)]);
    expect(plan.withoutReview().items, isEmpty);
  });

  test('a record the app skips by its own rule still goes', () {
    final skipped = DinzoPlanItem(
      kind: DinzoPlanKind.remove,
      transaction: pix,
      existing: gone,
      skipReason: DinzoSkipReason.investment,
    );
    expect(DinzoSyncPlan([skipped]).withoutReview().items, [skipped]);
  });
}
