import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/people/owner-move.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/automatic-writes.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:aupp/demo/demo-mode.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/database/sqlite-database.dart';

import 'dinzo-api.dart';
import 'dinzo-sync-engine.dart';
import 'dinzo-sync-log.dart';
import 'dinzo-sync-service.dart';

import 'package:aupp/dinzo/daily-money.dart';

enum DinzoAutoSyncState { running, applied, needsReview, failed }

class DinzoAutoSyncStatus {
  final DinzoAutoSyncState state;
  final String message;

  /// The fetched plan, kept so the review opens without fetching again.
  final DinzoPreparedSync? prepared;

  /// What came in, one line per record (sync history lines), for the
  /// notification.
  final List<String> details;

  /// Progress of a running sync, when it is countable (investment positions).
  final int? done;
  final int? total;

  const DinzoAutoSyncStatus(
    this.state,
    this.message, {
    this.prepared,
    this.details = const [],
    this.done,
    this.total,
  });
}

/// Quick sync on app open: applied on its own
/// when there is nothing to decide, otherwise left for review on the
/// Extrato. Never runs before the first (full, manual) sync, nor while the
/// sync screen is open.
class DinzoAutoSync {
  static final _logger = Logger.withClass(DinzoAutoSync);

  /// What the Extrato shows; null = nothing to show.
  static final ValueNotifier<DinzoAutoSyncStatus?> status = ValueNotifier(null);

  /// Opening the app again within this time does not sync again.
  static const Duration minInterval = Duration(minutes: 10);

  /// Banks are asked to refresh only when the last sync is older than this
  /// (the refresh is slow and rate limited).
  static const Duration bankRefreshInterval = Duration(hours: 1);

  static DateTime? _lastAttempt;
  static Completer<void>? _running;
  static int _paused = 0;

  /// The sync screen holds this while open, so the two never apply the same
  /// plan twice.
  static void pause() => _paused++;
  static void resume() => _paused = _paused > 0 ? _paused - 1 : 0;

  /// Completes when no automatic sync is running.
  static Future<void> whenIdle() => _running?.future ?? Future.value();

  /// What keeps a plan from being applied without the user: conflicts with
  /// local edits, records whose transaction is gone from the Dinzo (or that
  /// were edited here) and records without a category. A record the app now
  /// skips by its own rule ([DinzoSyncEngine.skipReason]), its transaction
  /// still there, goes by itself: waiting for the user would hold back the
  /// whole sync, the wallet to invest included.
  static List<String> reviewReasons(DinzoSyncPlan plan) {
    final conflicts = plan.ofKind(DinzoPlanKind.conflict).length;
    final removals = plan
        .ofKind(DinzoPlanKind.remove)
        .where((i) => i.skipReason == null || !i.selected)
        .length;
    final noCategory = plan.items
        .where((i) => i.selected && i.needsCategory)
        .length;
    return [
      if (conflicts > 0)
        '$conflicts ${conflicts == 1 ? 'conflito' : 'conflitos'}',
      if (removals > 0)
        '$removals ${removals == 1 ? 'removido' : 'removidos'} na Dinzo',
      if (noCategory > 0) '$noCategory sem categoria',
    ];
  }

  static Future<void> run({bool force = false}) =>
      AutomaticWrites.run(() => _run(force: force));

  static Future<void> _run({required bool force}) async {
    // The database sync first: never over data arriving from the server.
    await HybridSync.whenIdle();
    if (_running != null ||
        _paused > 0 ||
        DemoMode.active ||
        SqliteDatabase.readOnly) {
      return;
    }
    if (DinzoSyncService.apiKey == null || DinzoSyncService.lastSync == null) {
      return;
    }
    final now = DateTime.now();
    if (!force &&
        _lastAttempt != null &&
        now.difference(_lastAttempt!) < minInterval) {
      return;
    }
    _lastAttempt = now;
    final running = _running = Completer<void>();
    final previous = status.value;
    _status = const DinzoAutoSyncStatus(
      DinzoAutoSyncState.running,
      'Sincronizando com a Dinzo…',
    );
    try {
      // Once a month one device brings the whole history, not only what is
      // new; the mark goes to the others with the preferences.
      final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
      final wholeMonth =
          ServiceConfig.sharedPreferences?.getString(PreferencesKeys.dinzoFullMonth) !=
          month;
      if (wholeMonth) {
        _status = const DinzoAutoSyncStatus(
          DinzoAutoSyncState.running,
          'Sync completo do mês com a Dinzo…',
        );
      }
      // Each person's transactions into her own database.
      for (final space in Spaces.here) {
        await Spaces.runInSpace(space, () => _runSpace(force, now, whole: wholeMonth));
      }
      if (wholeMonth) {
        await ServiceConfig.sharedPreferences?.setString(
          PreferencesKeys.dinzoFullMonth,
          month,
        );
        // The preferences travel in the home space's file: it goes now, so
        // the other devices know it is done.
        await Spaces.runInSpace(Spaces.home, () async => HybridSync.noteDatabaseWrite());
      }
    } on DinzoApiException catch (e, st) {
      _logger.handle(e, st, 'Automatic sync failed');
      await _logError('${e.status ?? ''} ${e.code}: ${e.message}');
      _status = DinzoAutoSyncStatus(
        DinzoAutoSyncState.failed,
        e.code == 'missing_key'
            ? 'Configure a chave da Dinzo para sincronizar.'
            : 'Sync automático da Dinzo falhou (${e.code}).',
      );
    } catch (e, st) {
      // Mostly no network: stay quiet and keep whatever was shown before.
      _logger.handle(e, st, 'Automatic sync failed');
      await _logError('$e');
      _status = previous?.state == DinzoAutoSyncState.running
          ? null
          : previous;
    } finally {
      _running = null;
      running.complete();
    }
  }

  /// One space's sync, in that space ([Spaces.runInSpace]).
  static Future<void> _runSpace(
    bool force,
    DateTime now, {
    bool whole = false,
  }) async {
    // A connection that came to this person, or the month's whole sync:
    // everything, by itself.
    final pending = OwnerMove.fullSyncPending(Spaces.current) || whole;
    // After a restore the first sync must be the full one, on the screen.
    if (!pending && !await DailyMoney.started()) return;
    final last = DinzoSyncService.lastSync;
    final prepared = await DinzoSyncService.prepare(
      full: pending,
      refreshBanks:
          force || last == null || now.difference(last) > bankRefreshInterval,
    );
    if (_paused > 0) {
      // The sync screen opened meanwhile: it fetches and applies itself.
      _status = null;
      return;
    }
    final reasons = reviewReasons(prepared.plan);
    if (reasons.isNotEmpty) {
      // What needs no decision goes in now; only the rest waits, and the
      // review screen shows only that.
      prepared.plan = prepared.plan.withoutReview();
      final result = await DinzoSyncService.apply(prepared, trigger: 'auto');
      prepared.linkedRecords = await DinzoSyncService.linkedRecords();
      prepared.replan();
      final applied = result.created + result.updated + result.removed;
      final message =
          'Sync da Dinzo precisa de revisão: ${reasons.join(', ')}'
          '${applied > 0 ? ' · o resto entrou (${result.summary})' : ''}.';
      await DinzoSyncLog.add(
        DinzoSyncLogEntry(
          at: DateTime.now(),
          trigger: 'auto',
          mode: 'rápido',
          outcome: 'revisar',
          summary: message,
          items: [
            for (final i in prepared.plan.items)
              if (i.kind == DinzoPlanKind.conflict ||
                  i.kind == DinzoPlanKind.remove ||
                  (i.selected && i.needsCategory))
                '? ${i.kind.name} ${i.existing?.title ?? i.desired?.title} '
                    '(dinzo ${i.transaction?.id ?? i.existing?.dinzoId})',
          ],
        ),
      );
      // Only the space on screen opens the review: its plan is for its
      // database.
      if (Spaces.current != Spaces.active) return;
      _status = DinzoAutoSyncStatus(
        DinzoAutoSyncState.needsReview,
        message,
        prepared: prepared,
      );
      return;
    }
    final result = await DinzoSyncService.apply(prepared, trigger: 'auto');
    if (pending) await OwnerMove.clearPending(Spaces.current);
    final changed = result.created + result.updated + result.removed;
    _status = changed == 0
        ? null
        : DinzoAutoSyncStatus(
            DinzoAutoSyncState.applied,
            'Dinzo: ${result.created} novos, ${result.updated} '
            'atualizados, ${result.removed} removidos.',
            details: result.items,
          );
  }

  static Future<void> _logError(String error) => DinzoSyncLog.add(
    DinzoSyncLogEntry(
      at: DateTime.now(),
      trigger: 'auto',
      mode: 'rápido',
      outcome: 'erro',
      summary: error,
    ),
  );

  /// The user dealt with it (closed the banner or applied on the screen).
  static void clear() => _status = null;

  /// Set for the screens, outside any space's zone.
  static set _status(DinzoAutoSyncStatus? value) =>
      Zone.root.run(() => status.value = value);
}
