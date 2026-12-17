// In the browser the settings show only what works there.
import 'package:aupp/services/app-platform.dart';
import 'package:aupp/settings/settings-page.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
  });

  tearDown(() => AppPlatform.webForTesting = null);

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(home: TabSettings()));
    await tester.pump();
  }

  testWidgets('the browser shows only what works there', (tester) async {
    AppPlatform.webForTesting = true;
    await open(tester);
    expect(find.text('Servidor'), findsOneWidget);
    // The whole list, to its end.
    await tester.scrollUntilVisible(find.text('Etiquetas'), 200);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Histórico'), findsOneWidget);
    expect(find.text('Disfarce'), findsNothing);
  });

  testWidgets('a device shows them', (tester) async {
    AppPlatform.webForTesting = false;
    await open(tester);
    await tester.scrollUntilVisible(find.text('Disfarce'), 200);
    expect(find.text('Disfarce'), findsOneWidget);
  });
}
