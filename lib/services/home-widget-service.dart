import 'dart:convert';

import 'package:aupp/livros/livros-api.dart';
import 'package:aupp/api/api-client.dart';
import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/services/app-platform.dart';
import 'package:aupp/people/person-view.dart';
import 'package:aupp/accounts/money-accounts.dart';

import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';
import 'package:aupp/dashboard/dashboard-data.dart';
import 'package:aupp/dashboard/due-bills.dart';
import 'package:aupp/dinzo/estimate-link.dart';
import 'package:aupp/services/recurrent-record-service.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/services/database/database-interface.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/style.dart';

/// Android home screen widgets: the calendar of the days something is due
/// and the book being read.
///
/// The native side draws them; refresh happens on app events (record
/// changes, launch) plus a manual refresh, and Android additionally redraws
/// on its own schedule.
class HomeWidgetService {
  static final _logger = Logger.withClass(HomeWidgetService);

  static const String _providerPackage = 'app.aupp.widget';
  static const String calendarProvider =
      '$_providerPackage.AuppCalendarWidgetProvider';
  static const String livrosLeituraProvider = '$_providerPackage.LeituraWidget';

  /// Bills overdue this many days still show, as on the Início.
  static const _overdueDays = 7;

  /// Widgets are an Android-only feature in this app.
  static bool get isSupported => AppPlatform.isAndroid;

  static DatabaseInterface get _database => ServiceConfig.database;

  /// Recomputes every widget's data and pushes an update. Best effort:
  /// failures only log so callers (UI event handlers) never break.
  static Future<void> refreshAll() async {
    // The demo's made-up numbers never reach the home screen.
    if (!isSupported) return;
    try {
      const dark = true;
      await HomeWidget.saveWidgetData<bool>('aupp_dark', dark);
      // App's own background so widgets blend in (dynamic seed theme:
      // read the live theme, fall back to the default seed scheme).
      const brightness = Brightness.dark;
      final surface =
          MaterialThemeInstance.currentTheme?.colorScheme.surface ??
          ColorScheme.fromSeed(
            seedColor: MaterialThemeInstance.defaultSeedColor,
            brightness: brightness,
          ).surface;
      await HomeWidget.saveWidgetData(
        'aupp_background_color',
        surface.toARGB32(),
      );
      await _refreshCalendar();
      await refreshReminders();
      await refreshLivros();
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to refresh home screen widgets');
    }
  }

  /// The bills of the calendar, as the Início finds them ([DueBills]),
  /// through the weeks the calendar shows.
  static Future<void> _refreshCalendar() async {
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day - _overdueDays);
    final records = MoneyAccounts.withoutTransfers(
      await _database.getAllRecordsInInterval(from, now),
    ).whereType<Record>().toList();
    final upcoming = PersonView.filter(
      await RecurrentRecordService().updateRecurrentRecords(
        DateTime(now.year, now.month + 2, 7).toUtc(),
      ),
    );
    EstimateLink.markMatches([...records, ...upcoming]);
    await saveDueDays(await DueBills.find(records, upcoming));
  }

  /// Calendar widget: only the days something is due (Pix and boletos not
  /// paid yet, and the Dinzo's card bills), never what or how much. The
  /// native side colors them by how near they are, also on days the app
  /// stays closed.
  static Future<void> saveDueDays(List<Record> bills) async {
    if (!isSupported) return;
    try {
      final days = <String>{
        for (final r in bills)
          if (!r.markedPaid && DueBills.daysUntil(r.dateTime) >= -_overdueDays)
            _day(r.dateTime),
        for (final b
            in (await DashboardCache.load())?.upcomingBills(
                  person: PersonView.current,
                ) ??
                const <UpcomingBill>[])
          if (DueBills.daysUntil(b.dueDate) >= 0) _day(b.dueDate),
      };
      await HomeWidget.saveWidgetData('aupp_calendar_due', days.join(','));
      await HomeWidget.updateWidget(qualifiedAndroidName: calendarProvider);
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to refresh the calendar widget');
    }
  }

  /// Livros widget: the address and session so Android's own updates can
  /// fetch `/v1/livros/widget` with the app closed, and the latest answer so
  /// they draw at once. A crosspoint that is down keeps the last drawing.
  static Future<void> refreshLivros() async {
    final api = ApiClient.instance;
    if (!isSupported || api == null) return;
    try {
      final token = api.token;
      if (token == null) return;
      await HomeWidget.saveWidgetData('livros_api', api.server.toString());
      await HomeWidget.saveWidgetData('livros_token', token);
      final dados = await LivrosApi.widget();
      if (dados['situacao'] != 'fora_do_ar') {
        await HomeWidget.saveWidgetData('livros_dados', jsonEncode(dados));
      }
      await HomeWidget.updateWidget(qualifiedAndroidName: livrosLeituraProvider);
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to refresh the Livros widgets');
    }
  }

  /// Calendar widget: the days with an open reminder (a blue dot), from a
  /// week back through the six weeks the calendar shows.
  static Future<void> refreshReminders() async {
    if (!isSupported || ApiClient.instance == null) return;
    try {
      final now = DateTime.now();
      final days = await FamiliaApi.diasDeLembrete(
        DateTime(now.year, now.month, now.day - _overdueDays),
        DateTime(now.year, now.month, now.day + 42),
      );
      await HomeWidget.saveWidgetData(
        'aupp_calendar_lembretes',
        reminderDaysValue(days),
      );
      await HomeWidget.updateWidget(qualifiedAndroidName: calendarProvider);
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to refresh the calendar reminders');
    }
  }

  /// `yyyy-MM-dd` days, in order and once each, joined by commas.
  @visibleForTesting
  static String reminderDaysValue(List<DateTime> days) =>
      ({for (final d in days) _day(d)}.toList()..sort()).join(',');

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}
