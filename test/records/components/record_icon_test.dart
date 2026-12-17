import 'package:aupp/components/category_icon_circle.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/records/components/record-icon.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tz;

void main() {
  setUpAll(() {
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'UTC';
  });

  Record record(String title) => Record(
    -10,
    title,
    Category('Assinaturas', categoryType: CategoryType.expense),
    DateTime.utc(2026, 12, 5, 12),
  );

  Future<CategoryIconCircle> circulo(WidgetTester tester, Record r) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: RecordIcon(r))));
    return tester.widget<CategoryIconCircle>(find.byType(CategoryIconCircle));
  }

  testWidgets('com marca, o logo dela', (tester) async {
    final c = await circulo(tester, record('Claude'));
    expect(c.imageAsset, 'assets/images/brands/claude.png');
  });

  testWidgets('sem marca, a categoria', (tester) async {
    final c = await circulo(tester, record('Padaria'));
    expect(c.imageAsset, isNull);
    expect(c.circleSize, 36);
  });
}
