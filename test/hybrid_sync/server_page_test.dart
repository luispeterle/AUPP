// "Servidor e integrações": self-hosted is always the login (never a token or
// a key to type); local is the folder; the integrations sit in the same page.
import 'package:aupp/hybrid_sync/hybrid-sync-page.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: HybridSyncPage()));
    await tester.pump();
  }

  testWidgets('self-hosted is the login, with no token nor key', (tester) async {
    await open(tester);
    await tester.tap(find.text('Self-hosted'));
    await tester.pump();
    expect(find.text('Usuário'), findsOneWidget);
    expect(find.text('Senha'), findsOneWidget);
    expect(find.text('Entrar'), findsOneWidget);
    expect(find.textContaining('Token'), findsNothing);
    expect(find.textContaining('token'), findsNothing);
    expect(find.text('Chave'), findsNothing);
  });

  testWidgets('local is the folder, and the integrations are here', (tester) async {
    await open(tester);
    await tester.tap(find.text('Local'));
    await tester.pump();
    expect(find.text('Pasta'), findsOneWidget);
    expect(find.text('Usuário'), findsNothing);
    await tester.scrollUntilVisible(find.text('Dinzo e cotações'), 200);
    expect(find.text('Dinzo e cotações'), findsOneWidget);
  });

  testWidgets('connected with a token from before: shows the account and Sair', (tester) async {
    await ServiceConfig.sharedPreferences!.setString('hybridSyncServer', 'https://srv.exemplo');
    await Secrets.write(Secrets.syncToken, 'tok-antigo');
    await open(tester);
    expect(find.text('Sair'), findsOneWidget);
    expect(find.text('srv.exemplo'), findsOneWidget);
    expect(find.text('Entrar'), findsNothing);
  });

  testWidgets('data not on the server: offers to send it', (tester) async {
    await ServiceConfig.sharedPreferences!.setString('hybridSyncServer', 'https://srv.exemplo');
    await ServiceConfig.sharedPreferences!.setBool('servidorAguardandoEnvio', true);
    await Secrets.write(Secrets.syncToken, 'tok');
    await open(tester);
    expect(find.text('Os dados deste aparelho ainda não estão no servidor'), findsOneWidget);
    expect(find.text('Enviar para o servidor'), findsOneWidget);
  });
}
