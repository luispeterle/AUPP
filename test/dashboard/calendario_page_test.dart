// The Início's calendar against the real AUPP API (made-up bills and
// reminders): the month's things by day, a day picked shows only its own.
import 'dart:io';

import 'package:aupp/api/api-database.dart';
import 'package:aupp/dashboard/agenda.dart';
import 'package:aupp/dashboard/calendario-page.dart';
import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/recurrent-period.dart';
import 'package:aupp/models/recurrent-record-pattern.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import '../api/api_server.dart';

void main() {
  late StartedApi servidor;
  late Directory dir;
  final agora = DateTime.now();
  final hoje = DateTime(agora.year, agora.month, agora.day);
  final amanha = hoje.add(const Duration(days: 1));

  setUpAll(() async {
    HttpOverrides.global = null;
    tz.initializeTimeZones();
    await initializeDateFormatting('pt_BR');
    ServiceConfig.localTimezone = 'America/Sao_Paulo';
    ServiceConfig.currencyLocale = const Locale('pt', 'BR');
    SharedPreferences.setMockInitialValues({
      PreferencesKeys.spacesHere: ['eu'],
    });
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    await Spaces.setHere(['eu']);
    dir = await Directory.systemTemp.createTemp('api-calendario');
    await createAppDatabase('${dir.path}/eu.db');
    servidor = await startApiServer({'eu': '${dir.path}/eu.db'});

    // A boleto every month, the next one tomorrow.
    await ApiDatabase.forSpace('eu').addRecurrentRecordPattern(
      RecurrentRecordPattern(
        -350,
        'Escola',
        Category('Casa', categoryType: CategoryType.expense),
        DateTime(amanha.year, amanha.month, amanha.day, 12).toUtc(),
        RecurrentPeriod.EveryMonth,
        timeZoneName: 'America/Sao_Paulo',
        tags: {'Boleto'},
      ),
    );
    await FamiliaApi.salvarLembrete(
      Lembrete(
        id: '',
        titulo: 'Vacina do gato',
        dia: hoje,
        repetir: 'nunca',
        compartilhado: false,
      ),
    );
  });

  tearDownAll(() async {
    await servidor.stop();
    await dir.delete(recursive: true);
  });

  test('a agenda traz o boleto e o lembrete nos seus dias', () async {
    final itens = await Agenda.carregar(
      hoje,
      DateTime(amanha.year, amanha.month + 1, amanha.day),
    );
    final boletos = itens.where((i) => i.tipo == AgendaTipo.pagamento);
    expect(boletos.map((i) => i.dia).take(2), [
      amanha,
      DateTime(amanha.year, amanha.month + 1, amanha.day),
    ]);
    expect(boletos.first.valor, 350);
    final lembrete = itens.singleWhere((i) => i.tipo == AgendaTipo.lembrete);
    expect((lembrete.dia, lembrete.lembrete!.titulo), (hoje, 'Vacina do gato'));
  });

  testWidgets('o dia escolhido mostra só o que é dele', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      const MaterialApp(
        locale: Locale('pt', 'BR'),
        supportedLocales: [Locale('pt', 'BR')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: CalendarioPage(),
      ),
    );
    bool ve(String texto) => find.text(texto).evaluate().isNotEmpty;
    for (var i = 0; i < 100 && !ve('Vacina do gato'); i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await t.pump();
    }
    // Today is picked: the reminder, not tomorrow's boleto.
    expect(ve('Vacina do gato'), isTrue);
    expect(ve('Escola'), isFalse);

    // Tomorrow picked: its boleto only (on the 1st, the grid's second one).
    final dia = find.text('${amanha.day}');
    await t.tap(amanha.month == hoje.month ? dia.first : dia.last);
    await t.pumpAndSettle();
    expect(ve('Escola'), isTrue);
    expect(ve('Vacina do gato'), isFalse);
    expect(find.text('Amanhã'), findsOneWidget);
  });
}
