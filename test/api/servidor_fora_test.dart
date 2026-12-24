// The home server off: "Fechar" leaves, "Consultar extrato" shows the Dinzo
// through the Worker and saves a new name there; the server back restarts.
import 'dart:convert';

import 'package:aupp/api/extrato-dinzo-page.dart';
import 'package:aupp/api/servidor-fora-page.dart';
import 'package:aupp/api/status-servidores.dart';
import 'package:aupp/dinzo/dinzo-api.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    await initializeDateFormatting('pt_BR');
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'workerServidor': 'https://worker.exemplo',
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Secrets.load();
  });

  testWidgets('fechar_chama_a_saida_e_sem_login_do_worker_nao_ha_extrato', (
    tester,
  ) async {
    var closed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ServidorForaPage(
          onClose: () async => closed++,
          isOnline: () async => false,
        ),
      ),
    );
    expect(find.text('Servidor fora do ar'), findsOneWidget);
    expect(find.text('Consultar extrato'), findsNothing);
    await tester.tap(find.text('Fechar'));
    expect(closed, 1);
  });

  testWidgets('status_abre_a_folha_dos_servicos', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: ServidorForaPage(isOnline: () async => false)),
    );
    await tester.tap(find.text('Status'));
    await tester.pump();
    expect(find.byType(StatusServidoresSheet), findsOneWidget);
  });

  testWidgets('servidor_de_volta_reinicia', (tester) async {
    var back = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ServidorForaPage(
          onBack: () async => back++,
          isOnline: () async => true,
          every: const Duration(seconds: 1),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(back, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('extrato_lista_e_renomeia', (tester) async {
    await Secrets.write(Secrets.workerToken, 'sessao-worker');
    final sent = <http.Request>[];
    var description = 'PIX LOJA';
    final client = MockClient((r) async {
      sent.add(r);
      expect(r.headers['Authorization'], 'Bearer sessao-worker');
      final path = r.url.path;
      if (r.method == 'PATCH') {
        description = (jsonDecode(r.body) as Map)['description'] as String;
        return http.Response('{}', 200);
      }
      final data = switch (path) {
        '/v1/dinzo/v1/categories' => [
          {'id': 'c1', 'title': 'Mercado'},
        ],
        '/v1/dinzo/v1/accounts' => [
          {'id': 'a1', 'type': 'BANK', 'title': 'Banco Teste'},
        ],
        _ => [
          {
            'id': 't1',
            'date': '2026-12-10',
            'type': 'DEBIT',
            'amount': 19.4,
            'description': description,
            'account_id': 'a1',
            'category_id': 'c1',
          },
        ],
      };
      return http.Response(
        jsonEncode({'data': data, 'has_more': false}),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        home: ExtratoDinzoPage(
          api: DinzoApi(client: client),
          month: DateTime(2026, 12),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('PIX LOJA'), findsOneWidget);
    expect(find.textContaining('Banco Teste · Mercado'), findsOneWidget);
    expect(sent.first.url.host, 'worker.exemplo');
    await tester.tap(find.text('PIX LOJA'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('nome')), 'Loja do bairro');
    await tester.tap(find.text('Salvar na Dinzo'));
    await tester.pumpAndSettle();
    final patch = sent.singleWhere((r) => r.method == 'PATCH');
    expect(patch.url.path, '/v1/dinzo/v1/transactions/t1');
    expect(jsonDecode(patch.body), {'description': 'Loja do bairro'});
    expect(find.text('Loja do bairro'), findsOneWidget);
  });
}
