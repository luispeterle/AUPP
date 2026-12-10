import 'package:flutter_test/flutter_test.dart';
import 'package:aupp/dinzo/split-payment.dart';
import 'package:aupp/models/record.dart';

/// A purchase paid all by a caixinha reads "Pago com / usando Investir",
/// not "R$ X de Investir · só o resto conta".
void main() {
  Record purchase(double v) => Record(v, 'Compra', null, DateTime.utc(2026));
  Record part(double v) => Record(v, 'Parte', null, DateTime.utc(2026));

  test('the caixinha paid it all', () {
    expect(SplitPayment.paysAll(purchase(-600), part(-600)), isTrue);
    expect(SplitPayment.paysAll(purchase(-600), part(-599.999)), isTrue);
  });

  test('part of it', () {
    expect(SplitPayment.paysAll(purchase(-600), part(-250)), isFalse);
  });
}
