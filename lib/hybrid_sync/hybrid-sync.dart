import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:http/http.dart' as http;
import 'package:aupp/hybrid_sync/login-crypto.dart';
import 'package:aupp/services/local-blobs.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/services/app-platform.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aupp/people/space-prefs.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' show join;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:aupp/demo/demo-mode.dart';
import 'package:aupp/dinzo/dinzo-auto-sync.dart';
import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/sync-extensions.dart';
import 'package:aupp/hybrid_sync/hybrid-sync-core.dart';
import 'package:aupp/hybrid_sync/sync-pieces.dart';
import 'package:aupp/hybrid_sync/hybrid-sync-merge.dart';
import 'package:aupp/hybrid_sync/sync-store.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/automatic-writes.dart';
import 'package:aupp/services/category-hierarchy.dart';
import 'package:aupp/services/database/change-log.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/database/sqlite-migration-service.dart';
import 'package:aupp/services/logger.dart';
import 'package:aupp/services/preferences-backup-service.dart';
import 'package:aupp/services/service-config.dart';
import 'package:uuid/uuid.dart';

/// Keeps phone and computer on the same data through one encrypted snapshot
/// (the database file and the portable preferences) in a folder that Syncthing
/// replicates.
///
/// A device sends when the user changed something. Data from another device is
/// joined into this one's by itself ([mergeDatabases]), row by row against the
/// copy of the last data both had (the base, one per revision, kept in
/// [_baseDir]): only what the other device changed arrives, and nothing
/// changed here is lost. Before each join this device's data stays as `.old`.
/// Without a base (the first sync) it still asks ([incoming], [conflict]), and taking
/// the other side replaces everything at startup. What the app does by itself
/// ([AutomaticWrites]) is not sent: each device redoes it.
/// Arguments of [_sealDatabase].
typedef _DatabaseSeal = ({
  String preferences,
  Uint8List database,
  SnapshotHeader header,
  Uint8List key,
  Uint8List salt,
  int iterations,
});

String _sealDatabase(_DatabaseSeal request) => sealSnapshotIterated((
  plain: packDatabase(request.preferences, request.database),
  header: request.header,
  key: request.key,
  salt: request.salt,
), request.iterations);

/// Arguments of [_sealManifest].
typedef _ManifestSeal = ({
  Uint8List plain,
  SnapshotHeader header,
  Uint8List key,
  Uint8List salt,
  int iterations,
});

String _sealManifest(_ManifestSeal request) => sealSnapshotIterated((
  plain: request.plain,
  header: request.header,
  key: request.key,
  salt: request.salt,
), request.iterations);

/// The sync state of one space ([Spaces]).
class _SpaceSync {
  bool backupStale = false;
  Timer? pushTimer;
  Future<void>? running;
  bool rerun = false;
  String? keyPassword;
  Uint8List? key;
  Uint8List? keySalt;
  int? keyIterations;
  CloudStore? cloud;

  /// The main file as last read: kept for the next start when it replaces
  /// the data here, so that start needs no network.
  String? lastRemoteText;

  /// Writes counted since start: a send clears the mark only if none came
  /// while it was on its way.
  int writes = 0;

  /// The server refused this device's token: nothing is asked again until
  /// the server is set up anew.
  bool denied = false;

  /// Version of the main file last read from the server; null when there was
  /// none (or the folder, which has no versions).
  String? remoteEtag;
}

/// What the sync is moving now, for the cloud next to the person button.
enum SyncTransfer { up, down }

class HybridSync {
  static final _states = <String, _SpaceSync>{};
  static _SpaceSync get _s =>
      _states.putIfAbsent(Spaces.current, _SpaceSync.new);

  static final _logger = Logger.withClass(HybridSync);

  static const fileName = 'aupp_sync.enc';

  static const remoteOldName = '$fileName.old';
  static const _oldSuffix = '.old';
  static const _oldPrefsSuffix = '.old.prefs.json';
  static const _incomingSuffix = '.incoming';

  /// Compatibility level of the data this app writes. Raise it in the version
  /// that changes the meaning or the shape of the data in a way older apps
  /// would read or write wrong (a breaking change). A device on an older app
  /// that finds a higher level stays read-only until updated ([readOnly]); a
  /// newer database schema does the same by itself.
  // 24: the main file holds an index of pieces (sync-pieces.dart); an app
  // before it cannot open it.
  static const dataCompat = 24;
  static const _maxChain = 200;
  static const _keepSafetyCopies = 5;
  /// Only long enough for one save (record, tags, history) to finish
  /// writing: then it goes. Longer in tests that need the send to wait.
  @visibleForTesting
  static Duration pushDelay = const Duration(milliseconds: 500);

  // Device-only: none of these is a portable preference, so they stay out of
  // the backup and of the snapshot.
  static const _folderPathKey = 'hybridSyncFolderPath';
  static const _folderUriKey = 'hybridSyncFolderUri';
  static const _serverKey = 'hybridSyncServer';
  static const _passwordKey = 'hybridSyncPassword';
  static String get _chainKey => _scoped('hybridSyncChain');
  static String get _dirtyKey => _scoped('hybridSyncDirty');
  static String get _prefsHashKey => _scoped('hybridSyncPrefsHash');
  static String get _applyPendingKey => _scoped('hybridSyncApplyPending');
  static String get _lastEventKey => _scoped('hybridSyncLastEvent');
  static String get _restorePendingKey => _scoped('hybridSyncRestorePending');
  static String get _restoreOldPendingKey => _scoped('hybridSyncRestoreOldPending');
  static String get _backupDayKey => _scoped('hybridSyncBackupDay');
  static String get _backupAtKey => _scoped('hybridSyncBackupAt');

  /// The day's backup, once made, is brought up to date at most this often:
  /// each change goes to the server at once, the safety copy need not.
  static const _backupEvery = Duration(hours: 1);
  static const _prefsHashVersionKey = 'hybridSyncPrefsHashVersion';
  static String get _lastEditKey => _scoped('hybridSyncLastEdit');
  static const _keepBases = 6;

  /// The space this work is for ([Spaces.current]) is this install's home:
  /// its state keeps the names it always had, and only it carries this
  /// device's preferences.
  static bool get _isHome => Spaces.current == Spaces.home;

  /// [key] for the current space: as it is for the home space, with
  /// `@<space>` for the others.
  static String _scoped(String key) =>
      _isHome ? key : '$key@${Spaces.current}';

  /// Raised when the set of portable preferences shrinks: what is hashed
  /// changes, and without this each device would see a change by the user
  /// after updating, then a conflict.
  static const _prefsHashVersion = 6;

  /// Device-only state pointing at the data being replaced (wallet ids change).
  /// The Dinzo key, other logins and the sync bookmarks stay: only the
  /// next sync's work depends on them.
  static const _staleKeys = <String>[];
  static const _staleKeyPrefixes = [
    'homePageWalletFilter_',
    'walletsTabWalletFilter_',
  ];

  /// Changes on both sides, waiting for the user (shown by the shell).
  static final conflict = ValueNotifier<SnapshotHeader?>(null);

  /// Newer data from another device with no change here, also waiting for the
  /// user: nothing replaces what is on this device without asking.
  static final incoming = ValueNotifier<SnapshotHeader?>(null);

  /// Data written by a newer app this one cannot follow ([needsNewerApp]):
  /// the database is open without writes and nothing is sent nor applied
  /// until the app is updated. Shown by the shell.
  static final readOnly = ValueNotifier<SnapshotHeader?>(null);

  /// What last happened, for the settings page.
  static final lastEvent = ValueNotifier<String?>(null);

  /// Raised after another device's data was joined into this one's while the
  /// app runs: the screens reload.
  static final dataArrived = ValueNotifier<int>(0);

  /// Sending (any file: data, backups) or receiving (data that came being
  /// put in); null when idle. Sending shows over receiving.
  static final transfer = ValueNotifier<SyncTransfer?>(null);
  static int _sending = 0;
  static int _receiving = 0;

  static Future<T> _moving<T>(SyncTransfer kind, Future<T> Function() work) async {
    kind == SyncTransfer.up ? _sending++ : _receiving++;
    _showTransfer();
    try {
      return await work();
    } finally {
      kind == SyncTransfer.up ? _sending-- : _receiving--;
      _showTransfer();
    }
  }

  static void _showTransfer() => transfer.value = _sending > 0
      ? SyncTransfer.up
      : _receiving > 0
      ? SyncTransfer.down
      : null;

  /// Something changed (even by the app itself) since today's backup.

  /// Swapped in the tests, to move to another day.
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;



  static String? _string(String key) {
    final value = ServiceConfig.sharedPreferences?.getString(key);
    return value == null || value.isEmpty ? null : value;
  }

  static String? get folderPath => _string(_folderPathKey);

  /// The sync server's address, when this device syncs through it.
  static String? get server => _string(_serverKey);

  /// Where the snapshots live: the server, when it is set up with this
  /// device's token; else the folder.
  static SyncStore get store {
    final url = server;
    final token = Secrets.cached(Secrets.syncToken);
    if (url != null && token != null) {
      return _s.cloud ??= CloudStore(
        url,
        token,
        Spaces.current,
        accessId: Secrets.cached(Secrets.accessId),
        accessSecret: Secrets.cached(Secrets.accessSecret),
      );
    }
    // The folder is the home space's only. With neither, nowhere: an empty
    // path would be the current directory.
    final path = folderPath;
    final uri = folderUri;
    if ((path == null || path.isEmpty) && uri == null) {
      throw StateError('Sem servidor nem pasta configurados');
    }
    return FolderStore(path: path ?? '', uri: uri);
  }


  /// Writes counted since start: a send clears the mark only if none came
  /// while it was on its way.

  /// Set up (a folder or the server), whether or not the vault opened.
  static bool get configured =>
      !DemoMode.active &&
      (server != null || (_isHome && folderPath != null));

  /// The server refused this device's token: nothing is asked again until
  /// the server is set up anew.
  static String? get folderUri => _string(_folderUriKey);
  /// The key that seals the snapshots, from the system's vault ([Secrets]).
  static String? get password => Secrets.cached(_secretName);

  /// The vault's name of the current space's key.
  static String get _secretName =>
      _isHome ? Secrets.syncKey : '${Secrets.syncKey}@${Spaces.current}';

  /// Stores the key in the vault; where there is none, where it always was.
  static Future<void> _setPassword(String? value) async {
    if (Secrets.available) {
      try {
        await Secrets.write(_secretName, value);
        return;
      } on StateError {
        // No vault after all: where it always was.
      }
    }
    if (!_isHome) return;
    if (value == null) {
      await ServiceConfig.sharedPreferences!.remove(_passwordKey);
    } else {
      await ServiceConfig.sharedPreferences!.setString(_passwordKey, value);
    }
  }
  static bool get enabled =>
      !DemoMode.active &&
      password != null &&
      ((_isHome && folderPath != null) ||
          (server != null && Secrets.cached(Secrets.syncToken) != null));

  static List<String> get _chain =>
      ServiceConfig.sharedPreferences?.getStringList(_chainKey) ?? const [];

  /// Written in the readable header: the kind of device only, never the
  /// computer's name.
  static String get deviceName => AppPlatform.isWeb
      ? 'Navegador'
      : AppPlatform.isAndroid
      ? 'Celular'
      : 'Computador';

  static Future<void> _event(String message) async {
    final text = '$message · ${_clock(DateTime.now())}';
    if (_onScreen) Zone.root.run(() => lastEvent.value = text);
    await ServiceConfig.sharedPreferences?.setString(_lastEventKey, text);
    _logger.info(message);
  }

  /// The current space is the one the screens show: what it says reaches
  /// them; another space's sync works quietly.
  static bool get _onScreen => Spaces.current == Spaces.active;

  static void _show(ValueNotifier<SnapshotHeader?> notifier, SnapshotHeader? value) {
    if (_onScreen) Zone.root.run(() => notifier.value = value);
  }

  /// Runs [work] once for each space of this install, in that space.
  static Future<void> _eachSpace(Future<void> Function() work) async {
    for (final space in Spaces.here) {
      await Spaces.runInSpace(space, work);
    }
  }

  static String clockText(DateTime at) => _clock(at);

  static String _clock(DateTime at) =>
      '${at.day.toString().padLeft(2, '0')}/${at.month.toString().padLeft(2, '0')} '
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';

  /// "Celular, 30/10 18:40": who wrote a snapshot, for the conflict dialog.
  static String describe(SnapshotHeader header) =>
      '${header.device}, ${_clock(header.at)}';

  // ---------------------------------------------------------------------------
  // The folder

  static Future<String?> _readRemote() => _read(fileName);

  static Future<String?> _read(String name) async {
    final read = await store.read(name);
    if (name == fileName) {
      _s.remoteEtag = read?.etag;
      _s.lastRemoteText = read?.text;
    }
    return read?.text;
  }

  /// Syncthing replaces files atomically, and a half-written one fails to parse
  /// or to decrypt, so nothing here acts on a partial snapshot.
  static Future<SealedSnapshot?> _remote() async {
    final text = await _readRemote();
    if (text == null) return null;
    return SealedSnapshot.parse(text);
  }

  /// Version of the main file last read from the server; null when there was
  /// none (or the folder, which has no versions).

  static Future<void> _writeRemote(String text) =>
      _moving(SyncTransfer.up, () async {
        final cloud = store is CloudStore;
        final etag = await store.write(
          fileName,
          text,
          ifMatch: cloud ? _s.remoteEtag : null,
          create: cloud && _s.remoteEtag == null,
        );
        _s.remoteEtag = etag;
      });

  static Future<void> _write(String name, String text) =>
      _moving(SyncTransfer.up, () => store.write(name, text));

  static Future<List<String>> _listNames() => store.list();

  static Future<void> _delete(String name) => store.delete(name);

  // ---------------------------------------------------------------------------
  // Daily backups

  static String get _deviceSlug {
    if (AppPlatform.isAndroid) return 'celular';
    if (AppPlatform.isWeb) return 'navegador';
    final host = Platform.localHostname.toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9-]'),
      '-',
    );
    return 'pc-$host';
  }

  /// The day's backup follows the data: it is rewritten while the day lasts
  /// and the previous day's stays. An empty database never overwrites one: it
  /// would be the very thing a backup is here to survive.
  static Future<void> _updateDailyBackup({String? sealed}) async {
    final prefs = ServiceConfig.sharedPreferences!;
    final today = clock();
    final name = DailyBackup.nameFor(today, _deviceSlug);
    final madeToday = prefs.getString(_backupDayKey) == name;
    if (sealed == null && !_s.backupStale && madeToday) return;
    final lastAt = prefs.getInt(_backupAtKey);
    // A clock set back counts as time gone by, or it would wait for ever.
    final since = lastAt == null
        ? null
        : today.difference(DateTime.fromMillisecondsSinceEpoch(lastAt));
    if (madeToday && since != null && !since.isNegative && since < _backupEvery) {
      return;
    }
    if (await _localIsEmpty()) return;
    _s.backupStale = false;
    await _write(
      name,
      sealed ?? await _sealCurrent(rev: 'backup', chain: const []),
    );
    await prefs.setString(_backupDayKey, name);
    await prefs.setInt(_backupAtKey, today.millisecondsSinceEpoch);
    for (final old in backupsToDelete(await _listNames(), today)) {
      await _delete(old);
    }
  }

  /// The backups in the folder, newest first.
  static Future<List<DailyBackup>> listBackups() async {
    if (!enabled) return const [];
    final backups =
        (await _listNames()).map(DailyBackup.parse).nonNulls.toList()
          ..sort((a, b) => b.day.compareTo(a.day));
    return backups;
  }

  /// Replaces the data with a backup, at the next start (like arriving data).
  /// It then counts as a change by the user, and goes to the other devices.
  static Future<void> restoreBackup(DailyBackup backup) async {
    await ServiceConfig.sharedPreferences!.setString(
      _restorePendingKey,
      backup.name,
    );
    await _restartWhenIdle();
  }

  // ---------------------------------------------------------------------------
  // Keys and local state


  static Future<Uint8List> _keyFor(
    Uint8List salt, [
    int iterations = legacyIterations,
  ]) async {
    if (_s.key != null &&
        _s.keyPassword == password &&
        _s.keyIterations == iterations &&
        listEquals(_s.keySalt, salt)) {
      return _s.key!;
    }
    final kept = _keptKey(salt, iterations);
    final Uint8List key = kept ??
        await compute(deriveKeyIterated, (
          password: password!,
          salt: salt,
          iterations: iterations,
        ));
    if (kept == null) await _keepKey(salt, iterations, key);
    _s.key = key;
    _s.keySalt = salt;
    _s.keyPassword = password;
    _s.keyIterations = iterations;
    return key;
  }

  /// Keys already derived, in the vault beside the space's key (as secret
  /// as it): opening the app or switching the view never derives again. By
  /// password, salt and rounds; the last few.
  static String get _keptName => '$_secretName.derivadas';

  static String _keptId(Uint8List salt, int iterations) =>
      '${sha256.convert(utf8.encode(password!)).toString().substring(0, 16)}'
      ':${base64Encode(salt)}:$iterations';

  static Uint8List? _keptKey(Uint8List salt, int iterations) {
    final raw = Secrets.cached(_keptName);
    if (raw == null || password == null) return null;
    try {
      final value = (jsonDecode(raw) as Map)[_keptId(salt, iterations)];
      return value == null ? null : base64Decode(value as String);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _keepKey(Uint8List salt, int iterations, Uint8List key) async {
    if (password == null || !Secrets.available) return;
    Map<String, dynamic> kept;
    try {
      kept = Map<String, dynamic>.from(
        jsonDecode(Secrets.cached(_keptName) ?? '{}') as Map,
      );
    } catch (_) {
      kept = {};
    }
    kept[_keptId(salt, iterations)] = base64Encode(key);
    while (kept.length > 6) {
      kept.remove(kept.keys.first);
    }
    try {
      await Secrets.write(_keptName, jsonEncode(kept));
    } on StateError {
      // No vault: derived again next time.
    }
  }

  /// The key new snapshots are sealed with ([currentIterations]).
  static Future<(Uint8List, Uint8List)> _writeKey() async {
    final salt =
        _s.keyPassword == password &&
            _s.keySalt != null &&
            _s.keyIterations == currentIterations
        ? _s.keySalt!
        : randomBytes(16);
    return (await _keyFor(salt, currentIterations), salt);
  }

  static String _prefsHash() {
    final prefs = ServiceConfig.sharedPreferences!;
    final exported = PreferencesBackupService.exportPreferences(prefs);
    final keys = exported.keys.toList()..sort();
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              for (final k in keys) [k, exported[k]],
            ]),
          ),
        )
        .toString();
  }

  static bool get _dirty {
    final prefs = ServiceConfig.sharedPreferences!;
    if (prefs.getBool(_dirtyKey) ?? false) return true;
    // Only the home space carries this device's preferences.
    if (!_isHome) return false;
    final saved = prefs.getString(_prefsHashKey);
    return saved != null && saved != _prefsHash();
  }

  static Future<void> _setBase(List<String> chain) async {
    final prefs = ServiceConfig.sharedPreferences!;
    final capped = chain.length > _maxChain
        ? chain.sublist(chain.length - _maxChain)
        : chain;
    await prefs.setStringList(_chainKey, capped);
    await prefs.setString(_prefsHashKey, _prefsHash());
  }

  static Future<bool> _localIsEmpty() async =>
      await ServiceConfig.database.getCountRecords() == 0;

  // ---------------------------------------------------------------------------
  // Events from the app

  /// After every database write. What the app writes by itself (the Dinzo,
  /// recurrences) goes to the other device too: one way for all the data.
  /// Only what the merge put in is not sent back. The last edit, which
  /// settles a field changed on both devices, stays the user's.
  static void noteDatabaseWrite() {
    // Set up but locked out of the vault: still marked, to go once it opens.
    if (!(enabled || configured) || readOnly.value != null) return;
    _s.writes++;
    _s.backupStale = true;
    if (AutomaticWrites.merging) return;
    ServiceConfig.sharedPreferences?.setBool(_dirtyKey, true);
    if (!AutomaticWrites.active) {
      ServiceConfig.sharedPreferences?.setInt(
        _lastEditKey,
        clock().millisecondsSinceEpoch,
      );
    }
    _s.pushTimer?.cancel();
    _s.pushTimer = Timer(pushDelay, () {
      // A login decides by itself what goes (data never sent waits to be
      // asked for): nothing leaves behind its back. Still marked to send.
      if (loginStep.value != null) return;
      _serialized(allowRestart: false);
    });
  }

  /// Leaving the app: sends what is waiting without the delay.
  static Future<void> flush() => _eachSpace(() async {
    if (!enabled || _s.denied) return;
    _s.pushTimer?.cancel();
    await _serialized(allowRestart: false);
  });

  /// Back to the app (or opened the page): new data arriving restarts the app.
  static Future<void> check() => _eachSpace(() async {
    if (!enabled && configured && password == null) {
      if (Secrets.sessionEnded) {
        if (_isHome) {
          await _event('O acesso deste navegador venceu: entre de novo');
        }
        return;
      }
      // Another person's database with no key here yet: it waits for it.
      if (!_isHome && Secrets.available) return;
      await _event('Cofre de senhas indisponível: a sincronização está parada');
      return;
    }
    if (!enabled || _s.denied) return;
    await _serialized(allowRestart: true);
  });

  /// The server says [space]'s [name] is now at [etag] ([SyncNotices]):
  /// fetched now, unless it is the version this device has (its own send).
  static Future<void> noticeFromServer(String space, String name, String etag) async {
    if (name != fileName || !Spaces.here.contains(space)) return;
    await Spaces.runInSpace(space, () async {
      if (etag == _s.remoteEtag || !enabled || _s.denied) return;
      await _serialized(allowRestart: false);
    });
  }

  static Future<void> _serialized({required bool allowRestart}) async {
    if (_s.running != null) {
      _s.rerun = true;
      return _s.running;
    }
    final running = _run(allowRestart: allowRestart);
    _s.running = running;
    try {
      await running;
    } finally {
      _s.running = null;
    }
    if (_s.rerun) {
      _s.rerun = false;
      await _serialized(allowRestart: false);
    }
  }

  static Future<void> _run({required bool allowRestart}) async {
    try {
      final remote = await _remote();
      // This device's data is not on the server yet: it goes only when the
      // person asks ([uploadLocal]), never by itself.
      if (remote == null && _awaiting) {
        await _event('Os dados deste aparelho ainda não estão no servidor');
        return;
      }
      if (remote != null && _isNewer(remote.header)) {
        // Only a file this key opens can say it comes from a newer app.
        await _openOrThrow(remote);
        await _enterReadOnly(remote.header);
        return;
      }
      final empty = await _localIsEmpty();
      final action = decideSync(
        localChain: _chain,
        dirty: _dirty,
        remote: remote?.header,
        localIsEmpty: empty,
      );
      if (action != SyncAction.apply) _show(incoming, null);
      if (action != SyncAction.conflict) _show(conflict, null);
      switch (action) {
        case SyncAction.nothing:
          if (remote != null) await _ensureBase(remote);
        case SyncAction.push:
          await _push(remote?.header);
        case SyncAction.apply when empty:
          // Nothing here to lose: the data that came goes in now, with the
          // app open (the screens reload), never at the next start.
          await Future.wait([
            DinzoAutoSync.whenIdle(),
            SyncExtensions.whenIdle(),
          ]);
          await _moving(SyncTransfer.down, () => _apply(remote!));
          await SpacePrefs.load();
          // What came is not a change of this device's to send back.
          await AutomaticWrites.runMerge(() async => SqliteDatabase.notifyChanged());
          SqliteDatabase.forScreens(() => dataArrived.value++);
        case SyncAction.apply || SyncAction.conflict:
          final ancestor = await _ancestorFor(remote!.header);
          if (ancestor != null) {
            await Future.wait([
              DinzoAutoSync.whenIdle(),
              SyncExtensions.whenIdle(),
            ]);
            final merged = await _moving(
              SyncTransfer.down,
              () => _merge(remote, ancestor),
            );
            if (merged && _isHome) await onHomeMerged?.call();
            if (merged) {
              await SpacePrefs.load();
              SqliteDatabase.forScreens(() => dataArrived.value++);
            }
          } else if (action == SyncAction.apply) {
            _show(incoming, remote.header);
          } else {
            _show(conflict, remote.header);
          }
      }
      await _updateDailyBackup();
    } on FormatException catch (e, st) {
      // Mid-transfer or damaged: the next check looks again.
      _logger.handle(e, st, 'Unreadable sync snapshot');
    } on SyncDenied {
      _s.denied = true;
      await _event('Servidor recusou o acesso');
      // In the browser the session ran out or was taken away: back to the
      // login, with the data kept for the same user.
      if (AppPlatform.isWeb) {
        await Secrets.clearAll();
        await DemoMode.leaveAndRestart();
      }
    } catch (e, st) {
      _logger.handle(e, st, 'Hybrid sync failed');
      await _event('Falhou: $e');
    }
  }

  static Future<void> _push(SnapshotHeader? remote) async {
    final prefs = ServiceConfig.sharedPreferences!;
    final rev = const Uuid().v4().substring(0, 13);
    final chain = <String>[
      // Keeping over a conflict: the other device's history is part of this
      // one's, so that it receives this snapshot instead of asking again.
      ...?remote?.chain,
      if (remote != null) remote.rev,
      ..._chain,
    ];
    final unique = [
      ...{...chain},
      rev,
    ];
    final capped = unique.length > _maxChain
        ? unique.sublist(unique.length - _maxChain)
        : unique;

    // Cleared only once it is on the other side, and only if nothing was
    // written meanwhile: a process killed mid-upload still has it to send.
    final writesBefore = _s.writes;
    try {
      final sealed = await _sealInPieces(rev: rev, chain: capped);
      await _writeRemote(sealed);
      await _setBase(capped);
      if (_s.writes == writesBefore) await prefs.setBool(_dirtyKey, false);
      await _event(
        store is CloudStore ? 'Enviado para o servidor' : 'Enviado para a pasta',
      );
    } on SyncConflict {
      // Another device sent first: the next round reads it, joins and sends.
      await prefs.setBool(_dirtyKey, true);
      _s.remoteEtag = null;
      _s.rerun = true;
      await _event('Outro aparelho enviou antes: juntando');
    } catch (_) {
      await prefs.setBool(_dirtyKey, true);
      rethrow;
    }
  }

  /// The database file (a consistent copy, checked before it leaves this
  /// device: a damaged database is never sent) and the portable preferences,
  /// encrypted. All the heavy work runs off the UI thread.
  static Future<String> _sealCurrent({
    required String rev,
    required List<String> chain,
    bool keepAsBase = false,
  }) async {
    final (database, preferences) = await _currentForSending();
    if (keepAsBase) await _saveBase(rev, database, preferences);
    final (key, salt) = await _writeKey();
    return compute(_sealDatabase, (
      preferences: preferences,
      database: database,
      header: _header(rev, chain, payloadDatabase),
      key: key,
      salt: salt,
      iterations: currentIterations,
    ));
  }

  static SnapshotHeader _header(String rev, List<String> chain, String payload) =>
      SnapshotHeader(
        rev: rev,
        chain: chain,
        device: deviceName,
        at: clock(),
        dbVersion: SqliteDatabase.version,
        compat: dataCompat,
        appVersion: ServiceConfig.version ?? '?',
        payload: payload,
      );

  /// This device's database (checked: a damaged one never leaves) and the
  /// preferences that go with it.
  static Future<(Uint8List, String)> _currentForSending() async {
    final database = await SqliteDatabase.databaseBytes();
    if (database == null) throw StateError('Could not copy the database');
    final check = await SqliteDatabase.scratch('envio.db', database);
    try {
      if (await SqliteDatabase.checkDatabaseFile(check) == null) {
        throw StateError('The database failed its integrity check');
      }
    } finally {
      await SqliteDatabase.dropScratch(check);
    }
    // Another person's space carries back what came in its file, never this
    // device's preferences.
    final preferences = _isHome
        ? jsonEncode(
            PreferencesBackupService.exportPreferences(
              ServiceConfig.sharedPreferences!,
            ),
          )
        : await _passThrough();
    return (database, preferences);
  }

  // ---------------------------------------------------------------------------
  // Pieces: the main file is an index; each month is a file of its own

  static String _pieceBlob(String name) => '$_baseFolder/pedacos/$name';

  /// The index inside [remote] (a file in pieces).
  static Future<PieceManifest> _manifestOf(SealedSnapshot remote) async {
    final key = await _keyFor(remote.salt, remote.iterations);
    return PieceManifest.decode(await compute(openSnapshot, remote.openWith(key)));
  }

  /// The index of the file last read from the server, when it is one that
  /// opens here; null for a whole database or none.
  static Future<PieceManifest?> _lastRemoteManifest() async {
    final text = _s.lastRemoteText;
    if (text == null) return null;
    try {
      final remote = SealedSnapshot.parse(text);
      if (remote.header.payload != payloadManifest) return null;
      return await _manifestOf(remote);
    } catch (_) {
      return null;
    }
  }

  /// Seals this device's data as an index, sending first only the pieces
  /// the server does not have (a change: its month).
  static Future<String> _sealInPieces({
    required String rev,
    required List<String> chain,
  }) async {
    final (database, preferences) = await _currentForSending();
    await _saveBase(rev, database, preferences);
    final pieces = await splitDatabase(database);
    final previous = await _lastRemoteManifest();
    final salt = previous?.salt ?? randomBytes(16);
    final iterations = previous?.iterations ?? currentIterations;
    final keys = pieceKeys(await _keyFor(salt, iterations));
    final there = previous?.pieces.values.toSet() ?? const <String>{};
    final names = <String, String>{};
    final toSend = <(String, Uint8List)>[];
    for (final MapEntry(:key, :value) in pieces.entries) {
      final name = pieceName(keys.name, value);
      names[key] = name;
      if (!await LocalBlobs.exists(_pieceBlob(name))) {
        await LocalBlobs.write(_pieceBlob(name), value);
      }
      if (!there.contains(name)) toSend.add((name, value));
    }
    for (var i = 0; i < toSend.length; i += 6) {
      await Future.wait([
        for (final (name, plain) in toSend.skip(i).take(6))
          _writePiece(name, sealPiece(keys.seal, name, plain)),
      ]);
    }
    final (key, sealSalt) = await _writeKey();
    return compute(_sealManifest, (
      plain: PieceManifest(
        salt: salt,
        iterations: iterations,
        pieces: names,
        preferences: preferences,
      ).encode(),
      header: _header(rev, chain, payloadManifest),
      key: key,
      salt: sealSalt,
      iterations: currentIterations,
    ));
  }

  /// A piece goes once: if it is there already (same name, same content),
  /// nothing to do.
  static Future<void> _writePiece(String name, String text) =>
      _moving(SyncTransfer.up, () async {
        try {
          await store.write(name, text, create: store is CloudStore);
        } on SyncConflict {
          // Already on the server.
        }
      });

  /// The database and preferences in [remote]: a whole database, or put
  /// together from its pieces, fetching only the ones not here yet (all of
  /// them with [fresh], ignoring what is kept here).
  static Future<({String preferences, Uint8List database})> _contentOf(
    SealedSnapshot remote, {
    bool fresh = false,
  }) async {
    final key = await _keyFor(remote.salt, remote.iterations);
    final opened = await compute(openSnapshot, remote.openWith(key));
    if (remote.header.payload == payloadDatabase) {
      return compute(unpackDatabase, opened);
    }
    final manifest = PieceManifest.decode(opened);
    final contents = await _piecesOf(manifest, fresh: fresh);
    return (
      preferences: manifest.preferences,
      database: await assembleDatabase(contents),
    );
  }

  /// Each piece of [manifest], from here or from the server.
  static Future<Map<String, Uint8List>> _piecesOf(
    PieceManifest manifest, {
    bool fresh = false,
  }) async {
    final keys = pieceKeys(await _keyFor(manifest.salt, manifest.iterations));
    final contents = <String, Uint8List>{};
    final missing = <MapEntry<String, String>>[];
    for (final entry in manifest.pieces.entries) {
      final kept = fresh ? null : await LocalBlobs.read(_pieceBlob(entry.value));
      if (kept != null) {
        contents[entry.key] = kept;
      } else {
        missing.add(entry);
      }
    }
    for (var i = 0; i < missing.length; i += 6) {
      await Future.wait([
        for (final MapEntry(:key, :value) in missing.skip(i).take(6))
          () async {
            final text = await _read(value);
            if (text == null) {
              throw FormatException('Piece $key ($value) is not on the server');
            }
            final plain = openPiece(keys, value, text);
            await LocalBlobs.write(_pieceBlob(value), plain);
            contents[key] = plain;
          }(),
      ]);
    }
    return contents;
  }

  /// Throws [FormatException] when this key does not open [remote]: a
  /// header can be forged, the authenticated content cannot.
  static Future<void> _openOrThrow(SealedSnapshot remote) async {
    try {
      final key = await _keyFor(remote.salt, remote.iterations);
      await compute(openSnapshot, remote.openWith(key));
    } catch (_) {
      throw const FormatException('Snapshot this key does not open');
    }
  }

  static bool _isNewer(SnapshotHeader header) => needsNewerApp(
    header,
    compat: dataCompat,
    dbVersion: SqliteDatabase.version,
  );

  /// Data from a newer app: this device only reads until it is updated.
  static Future<void> _enterReadOnly(SnapshotHeader header) async {
    final first = readOnly.value == null;
    _show(readOnly, header);
    _show(conflict, null);
    _s.pushTimer?.cancel();
    if (!SqliteDatabase.readOnly) await SqliteDatabase.reopenReadOnly();
    if (first) {
      await _event(
        'Somente leitura: os dados de ${describe(header)} vêm de um app mais '
        'novo (${header.appVersion})',
      );
    }
  }

  /// The file the next start puts in place (server only), already here.
  static String get _pendingBlob => '$_baseFolder/pendente.enc';

  static Future<void> _restartWhenIdle() async {
    await Future.wait([DinzoAutoSync.whenIdle(), SyncExtensions.whenIdle()]);
    await DemoMode.leaveAndRestart();
  }

  // ---------------------------------------------------------------------------
  // Replacing the local data

  /// Called from main() before anything reads the database. What it puts
  /// in came from the other device: never sent back ([AutomaticWrites.runMerge]).
  static Future<void> startup() =>
      _eachSpace(() => AutomaticWrites.runMerge(_startup));

  static Future<void> _startup() async {
    final prefs = ServiceConfig.sharedPreferences;
    if (prefs == null) return;
    lastEvent.value = prefs.getString(_lastEventKey);
    if (!enabled) return;
    if (prefs.getInt(_prefsHashVersionKey) != _prefsHashVersion) {
      if (prefs.getString(_prefsHashKey) != null) {
        await prefs.setString(_prefsHashKey, _prefsHash());
      }
      await prefs.setInt(_prefsHashVersionKey, _prefsHashVersion);
    }
    try {
      if (prefs.getBool(_restoreOldPendingKey) ?? false) {
        await prefs.remove(_restoreOldPendingKey);
        await _restoreOld();
        return;
      }
      final restore = prefs.getString(_restorePendingKey);
      if (restore != null) {
        // Cleared first, so a failing restore can never loop.
        await prefs.remove(_restorePendingKey);
        await _restoreFromBackup(restore);
        return;
      }
      final pending = prefs.getBool(_applyPendingKey) ?? false;
      // Cleared first, so a failing restore can never loop.
      await prefs.remove(_applyPendingKey);
      final SealedSnapshot? remote;
      if (server != null) {
        // With the server, the start never waits for the network: only the
        // file already brought here goes in now; joining what changed
        // elsewhere comes after the screen is up ([check]).
        if (!pending) return;
        final text = await LocalBlobs.readText(_pendingBlob);
        await LocalBlobs.delete(_pendingBlob);
        if (text == null) return;
        remote = SealedSnapshot.parse(text);
      } else {
        remote = await _remote();
      }
      if (remote == null) return;
      if (_isNewer(remote.header)) {
        await _openOrThrow(remote);
        await _enterReadOnly(remote.header);
        return;
      }
      final action = decideSync(
        localChain: _chain,
        dirty: _dirty,
        remote: remote.header,
        localIsEmpty: await _localIsEmpty(),
      );
      // Replacing everything without a choice by the user only when there is
      // nothing here to lose. Otherwise both sides join, if a base is known.
      if (pending || (action == SyncAction.apply && await _localIsEmpty())) {
        await _apply(remote);
      } else if (action == SyncAction.apply || action == SyncAction.conflict) {
        final ancestor = await _ancestorFor(remote.header);
        if (ancestor != null) await _merge(remote, ancestor);
      } else if (action == SyncAction.nothing) {
        await _ensureBase(remote);
      }
    } on FormatException catch (e, st) {
      _logger.handle(e, st, 'Unreadable sync snapshot');
    } catch (e, st) {
      _logger.handle(e, st, 'Hybrid sync failed at startup');
      await _event('Falhou: $e');
    }
  }

  static Future<void> _restoreFromBackup(String name) async {
    final text = await _read(name);
    if (text == null) {
      await _event('Backup não encontrado: nada foi alterado');
      return;
    }
    final backup = SealedSnapshot.parse(text);
    if (!await _replaceWith(backup)) return;
    await ServiceConfig.sharedPreferences!.setBool(_dirtyKey, true);
    await _event('Restaurado o backup de ${describe(backup.header)}');
  }

  /// Takes what is in the folder: this device is now in step with it.
  static Future<void> _apply(SealedSnapshot remote) async {
    if (!await _replaceWith(remote)) return;
    await ServiceConfig.sharedPreferences!.setBool(_dirtyKey, false);
    await _setBase([...remote.header.chain, remote.header.rev]);
    await _ensureBase(remote);
    _show(conflict, null);
    _show(incoming, null);
    final what = 'Usou os dados de ${describe(remote.header)}';
    await _logDecision('$what; os daqui ficaram em $_oldHint');
    await _event('Atualizado com os dados de ${describe(remote.header)}');
  }

  /// Nothing is touched until the snapshot decrypts and passes the checks, and
  /// a copy of the local data stays in [_safetyDir]; a failed restore puts it
  /// back.
  static Future<bool> _replaceWith(SealedSnapshot remote) async {
    if (_isNewer(remote.header)) {
      await _event(
        'Dados de ${remote.header.device} vêm de um app mais novo: '
        'atualize este aparelho',
      );
      return false;
    }
    final ({String preferences, Uint8List database}) unpacked;
    try {
      unpacked = await _contentOf(remote);
    } catch (e, st) {
      _logger.handle(e, st, 'Could not open the sync snapshot');
      await _event('Senha errada ou arquivo danificado: nada foi alterado');
      return false;
    }
    return _replaceFile(unpacked.database, unpacked.preferences);
  }

  /// Writes the new file next to the database, checks it there, and only then
  /// keeps a copy of what is here and swaps. Fails with nothing changed if the
  /// file is damaged, or empty while this device has data.
  static Future<bool> _replaceFile(
    Uint8List database,
    String preferences,
  ) async {
    if (AppPlatform.isWeb) return _replaceInBrowser(database, preferences);
    final dir = await SqliteDatabase.getDatabaseDirectory();
    final target = join(dir, SqliteDatabase.currentFileName);
    final fresh = File('$target$_incomingSuffix');
    try {
      await fresh.writeAsBytes(database, flush: true);
      final records = await SqliteDatabase.checkDatabaseFile(fresh.path);
      if (records == null || (records == 0 && !await _localIsEmpty())) {
        await _event('Arquivo recebido com problema: nada foi alterado');
        return false;
      }
      await _keepOld();
      final prefs = ServiceConfig.sharedPreferences!;
      await _clearStalePrefs();
      try {
        await SqliteDatabase.swapDatabaseFile(fresh);
      } catch (e, st) {
        _logger.handle(e, st, 'Could not swap the database file');
        await _putOldBack();
        await _event('Não consegui restaurar: seus dados foram mantidos');
        return false;
      }
      if (_isHome) {
        final decoded = jsonDecode(preferences) as Map<String, dynamic>;
        await PreferencesBackupService.restorePreferences(prefs, decoded);
      }
      await CategoryHierarchy.refresh();
      _s.backupStale = true;
      return true;
    } finally {
      if (await fresh.exists()) await fresh.delete();
    }
  }

  /// [_replaceFile] in the browser: checked as a scratch database, the data
  /// here kept as `.old` in [LocalBlobs], then the bytes swapped in.
  static Future<bool> _replaceInBrowser(
    Uint8List database,
    String preferences,
  ) async {
    final fresh = await SqliteDatabase.scratch('recebido.db', database);
    try {
      final records = await SqliteDatabase.checkDatabaseFile(fresh);
      if (records == null || (records == 0 && !await _localIsEmpty())) {
        await _event('Arquivo recebido com problema: nada foi alterado');
        return false;
      }
    } finally {
      await SqliteDatabase.dropScratch(fresh);
    }
    await _keepOld();
    await _clearStalePrefs();
    try {
      await SqliteDatabase.replaceWithBytes(database);
    } catch (e, st) {
      _logger.handle(e, st, 'Could not swap the database');
      await _putOldBack();
      await _event('Não consegui restaurar: seus dados foram mantidos');
      return false;
    }
    if (_isHome) {
      final decoded = jsonDecode(preferences) as Map<String, dynamic>;
      await PreferencesBackupService.restorePreferences(
        ServiceConfig.sharedPreferences!,
        decoded,
      );
    }
    await CategoryHierarchy.refresh();
    _s.backupStale = true;
    return true;
  }

  static Future<void> _clearStalePrefs() async {
    final prefs = ServiceConfig.sharedPreferences!;
    for (final key in _staleKeys) {
      await prefs.remove(key);
    }
    for (final key in prefs.getKeys().toList()) {
      if (_staleKeyPrefixes.any(key.startsWith)) await prefs.remove(key);
    }
  }

  static Future<Directory> _safetyDir() async {
    final base = await getApplicationSupportDirectory();
    final dir = join(base.path, 'hybrid_sync_safety');
    return Directory(_isHome ? dir : join(dir, Spaces.current))
        .create(recursive: true);
  }

  static Future<String> _oldPath() async => join(
    await SqliteDatabase.getDatabaseDirectory(),
    '${SqliteDatabase.currentFileName}$_oldSuffix',
  );

  static String get _oldHint => '${SqliteDatabase.currentFileName}$_oldSuffix';

  /// In the browser, `.old` and the safety copies live in [LocalBlobs].
  static String get _oldBlob => 'hybrid_sync_old/$_oldHint.db';
  static String get _oldPrefsBlob => 'hybrid_sync_old/$_oldHint.prefs.json';
  static String get _safetyFolder =>
      _isHome ? 'hybrid_sync_safety/' : 'hybrid_sync_safety/${Spaces.current}/';

  /// When the data on this device was kept as `.old`; null if there is none.
  static Future<DateTime?> oldDataDate() async {
    if (AppPlatform.isWeb) {
      final stamp = ServiceConfig.sharedPreferences?.getInt(_scoped('hybridSyncOldAt'));
      return stamp == null ? null : DateTime.fromMillisecondsSinceEpoch(stamp);
    }
    final old = File(await _oldPath());
    return await old.exists() ? (await old.stat()).modified : null;
  }

  /// The data here becomes `movements.db.old`, with its preferences next to it
  /// (never in the sync folder); the `.old` it replaces goes to [_safetyDir],
  /// which keeps the last few.
  static Future<void> _keepOld() async {
    if (AppPlatform.isWeb) return _keepOldInBrowser();
    final path = await _oldPath();
    final prefsFile = File(
      path.substring(0, path.length - _oldSuffix.length) + _oldPrefsSuffix,
    );
    final old = File(path);
    if (await old.exists()) {
      final dir = await _safetyDir();
      final stamp = (await old.stat()).modified.millisecondsSinceEpoch;
      await old.rename(join(dir.path, 'before_$stamp.db'));
      if (await prefsFile.exists()) {
        await prefsFile.rename(join(dir.path, 'before_$stamp.prefs.json'));
      }
      final copies =
          dir
              .listSync()
              .whereType<File>()
              .where((file) => !file.path.endsWith('.prefs.json'))
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));
      for (final extra in copies.take(
        (copies.length - _keepSafetyCopies).clamp(0, copies.length),
      )) {
        final sidecar = File(
          extra.path.replaceAll(RegExp(r'\.db$'), '.prefs.json'),
        );
        if (await sidecar.exists()) await sidecar.delete();
        await extra.delete();
      }
    }
    final copy = await SqliteDatabase.createDatabaseSnapshot();
    if (copy == null) throw StateError('Could not copy the database');
    try {
      await copy.rename(path);
    } on FileSystemException {
      // The temporary directory can be on another disk.
      await copy.copy(path);
      await copy.delete();
    }
    await prefsFile.writeAsString(
      jsonEncode(
        PreferencesBackupService.exportPreferences(
          ServiceConfig.sharedPreferences!,
        ),
      ),
      flush: true,
    );
  }

  static Future<void> _keepOldInBrowser() async {
    final prefs = ServiceConfig.sharedPreferences!;
    final previous = await LocalBlobs.read(_oldBlob);
    if (previous != null) {
      final stamp = prefs.getInt(_scoped('hybridSyncOldAt')) ?? 0;
      await LocalBlobs.write('${_safetyFolder}before_$stamp.db', previous);
      final previousPrefs = await LocalBlobs.readText(_oldPrefsBlob);
      if (previousPrefs != null) {
        await LocalBlobs.writeText(
          '${_safetyFolder}before_$stamp.prefs.json',
          previousPrefs,
        );
      }
      final copies = [
        for (final name in await LocalBlobs.list(_safetyFolder))
          if (name.endsWith('.db') && !name.substring(_safetyFolder.length).contains('/'))
            name,
      ];
      for (final extra in copies.skip(_keepSafetyCopies)) {
        await LocalBlobs.delete(extra);
        await LocalBlobs.delete(extra.replaceAll(RegExp(r'\.db$'), '.prefs.json'));
      }
    }
    final now = await SqliteDatabase.databaseBytes();
    if (now == null) throw StateError('Could not copy the database');
    await LocalBlobs.write(_oldBlob, now);
    await LocalBlobs.writeText(
      _oldPrefsBlob,
      jsonEncode(PreferencesBackupService.exportPreferences(prefs)),
    );
    await prefs.setInt(
      _scoped('hybridSyncOldAt'),
      DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// The swap failed: the `.old` just made goes back in place.
  static Future<void> _putOldBack() async {
    if (AppPlatform.isWeb) {
      final old = await LocalBlobs.read(_oldBlob);
      if (old != null) await SqliteDatabase.replaceWithBytes(old);
      return;
    }
    final path = await _oldPath();
    final copy = File('$path$_incomingSuffix');
    await File(path).copy(copy.path);
    await SqliteDatabase.swapDatabaseFile(copy);
  }

  /// Back to the data kept as `.old`; what is here becomes the new `.old`, so
  /// that this can be undone the same way. Counts as a change by the user.
  static Future<void> _restoreOld() async {
    if (AppPlatform.isWeb) {
      final old = await LocalBlobs.read(_oldBlob);
      if (old == null) {
        await _event('Não há versão anterior: nada foi alterado');
        return;
      }
      final preferences = await LocalBlobs.readText(_oldPrefsBlob) ?? '{}';
      if (!await _replaceFile(old, preferences)) return;
      await ServiceConfig.sharedPreferences!.setBool(_dirtyKey, true);
      await _logDecision('Voltou para a versão anterior');
      await _event('Voltou para a versão anterior');
      return;
    }
    final path = await _oldPath();
    final old = File(path);
    if (!await old.exists()) {
      await _event('Não há versão anterior: nada foi alterado');
      return;
    }
    final prefsFile = File(
      path.substring(0, path.length - _oldSuffix.length) + _oldPrefsSuffix,
    );
    final preferences = await prefsFile.exists()
        ? await prefsFile.readAsString()
        : '{}';
    if (!await _replaceFile(await old.readAsBytes(), preferences)) return;
    await ServiceConfig.sharedPreferences!.setBool(_dirtyKey, true);
    await _logDecision('Voltou para a versão anterior ($_oldHint)');
    await _event('Voltou para a versão anterior');
  }

  static Future<void> _logDecision(String what) async {
    final db = await SqliteDatabase.instance.database;
    if (db != null) await ChangeLog.syncDecision(db, what);
  }

  // ---------------------------------------------------------------------------
  // Joining both sides

  /// Where this space's bases live in [LocalBlobs]: on a device, the same
  /// folder as always.
  static String get _baseFolder =>
      _isHome ? 'hybrid_sync_base' : 'hybrid_sync_base/${Spaces.current}';

  /// The preferences that came in another person's file, carried back as
  /// they are: never read into this device, never replaced by its own.
  static Future<String> _passThrough() async =>
      await LocalBlobs.readText('$_baseFolder/passthrough.prefs.json') ?? '{}';

  static Future<void> _keepPassThrough(String preferences) =>
      LocalBlobs.writeText('$_baseFolder/passthrough.prefs.json', preferences);

  static Future<BlobFile> _baseFile(String rev, String suffix) async =>
      BlobFile('$_baseFolder/$rev$suffix');

  /// The data of [rev] as this device sent or received it: what the next join
  /// compares both sides with. The last few stay, for when two devices sent
  /// at the same time and one of them lost the folder.
  static Future<void> _saveBase(
    String rev,
    Uint8List database,
    String preferences,
  ) async {
    // The preferences first: a base's database never goes without them.
    await LocalBlobs.writeText('$_baseFolder/$rev.prefs.json', preferences);
    await LocalBlobs.write('$_baseFolder/$rev.db', database);
    final saved = [
      for (final name in await LocalBlobs.list('$_baseFolder/'))
        if (name.endsWith('.db') &&
            !name.substring(_baseFolder.length + 1).contains('/'))
          name,
    ];
    for (final old in saved.skip(_keepBases)) {
      await LocalBlobs.delete(old.replaceAll(RegExp(r'\.db$'), '.prefs.json'));
      await LocalBlobs.delete(old);
    }
  }

  /// The latest revision both this device and [remote] descend from, among
  /// the ones with a base here.
  static Future<String?> _ancestorFor(SnapshotHeader remote) async {
    for (final rev in _chain.reversed) {
      if (rev != remote.rev && !remote.chain.contains(rev)) continue;
      if (await (await _baseFile(rev, '.db')).exists()) return rev;
    }
    return null;
  }

  /// In step with [remote] but without its base (the first sync after
  /// updating the app): keeps it now, so that the next change joins.
  static Future<void> _ensureBase(SealedSnapshot remote) async {
    final rev = remote.header.rev;
    if (_chain.isEmpty || _chain.last != rev) return;
    if (await (await _baseFile(rev, '.db')).exists()) return;
    final opened = await _openDatabaseSnapshot(remote);
    if (opened != null) {
      await _saveBase(rev, opened.database, opened.preferences);
    }
  }

  /// The database and preferences inside [remote]; null when the password does
  /// not open it.
  static Future<({String preferences, Uint8List database})?>
  _openDatabaseSnapshot(SealedSnapshot remote) async {
    try {
      final unpacked = await _contentOf(remote);
      if (!_isHome) await _keepPassThrough(unpacked.preferences);
      return unpacked;
    } catch (e, st) {
      _logger.handle(e, st, 'Could not open the sync snapshot');
      return null;
    }
  }

  /// A copy of a database file in this app's current schema, for reading.
  static Future<Database> _openAligned(String path) =>
      databaseFactory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: SqliteDatabase.version,
          onUpgrade: SqliteMigrationService.onUpgradeCopy,
          singleInstance: AppPlatform.isWeb,
        ),
      );

  /// Joins [remote] into this device's data against the base of [ancestor].
  /// Returns whether anything here changed. Nothing is touched unless the
  /// file opens and passes the checks; the data here stays as `.old` first.
  static Future<bool> _merge(SealedSnapshot remote, String ancestor) =>
      // Its own writes (the change log too) are not a change by the user,
      // and never go back to where they came from.
      AutomaticWrites.runMerge(() => _mergeNow(remote, ancestor));

  static Future<bool> _mergeNow(SealedSnapshot remote, String ancestor) async {
    final header = remote.header;
    final opened = await _openDatabaseSnapshot(remote);
    if (opened == null) {
      await _event('Senha errada ou arquivo danificado: nada foi alterado');
      return false;
    }
    String? remotePath, basePath;
    Database? remoteDb, baseDb;
    try {
      remotePath = await SqliteDatabase.scratch('remoto.db', opened.database);
      basePath = await SqliteDatabase.scratch(
        'base.db',
        await (await _baseFile(ancestor, '.db')).readAsBytes(),
      );
      final records = await SqliteDatabase.checkDatabaseFile(remotePath);
      if (records == null || (records == 0 && !await _localIsEmpty())) {
        await _event('Arquivo recebido com problema: nada foi alterado');
        return false;
      }
      remoteDb = await _openAligned(remotePath);
      baseDb = await _openAligned(basePath);

      final prefs = ServiceConfig.sharedPreferences!;
      final wasDirty = _dirty;
      // A field changed on both sides goes to the most recent edit.
      final lastEdit = prefs.getInt(_lastEditKey);
      final remoteWins =
          !wasDirty ||
          (lastEdit != null &&
              header.at.isAfter(DateTime.fromMillisecondsSinceEpoch(lastEdit)));

      await _keepOld();
      final local = (await SqliteDatabase.instance.database)!;
      final report = await mergeDatabases(
        local: local,
        base: baseDb,
        remote: remoteDb,
        remoteWins: remoteWins,
      );

      // Only the home space's file carries this device's preferences.
      var prefsChanged = false;
      var prefConflicts = const <String>[];
      if (_isHome) {
        final basePrefsFile = await _baseFile(ancestor, '.prefs.json');
        final basePrefs = await basePrefsFile.exists()
            ? jsonDecode(await basePrefsFile.readAsString())
                  as Map<String, dynamic>
            : <String, dynamic>{};
        final localPrefs = PreferencesBackupService.exportPreferences(prefs);
        final joined = mergePreferences(
          base: basePrefs,
          local: localPrefs,
          remote: jsonDecode(opened.preferences) as Map<String, dynamic>,
          remoteWins: remoteWins,
        );
        prefsChanged = await _applyPreferences(localPrefs, joined.merged);
        prefConflicts = joined.conflicts;
      }

      await _saveBase(header.rev, opened.database, opened.preferences);
      _show(conflict, null);
      _show(incoming, null);

      final conflicts = [
        ...report.conflicts,
        for (final key in prefConflicts) 'Ajuste $key mudou nos dois',
      ];
      final changed = report.changed || prefsChanged;
      if (changed || conflicts.isNotEmpty) {
        final count = report.applied;
        await _logDecision(
          'Juntou os dados de ${describe(header)}: '
          '$count ${count == 1 ? 'alteração' : 'alterações'}'
          '${conflicts.isEmpty ? '' : '; ${conflicts.take(12).join('; ')}'}'
          '${conflicts.length > 12 ? '; e mais ${conflicts.length - 12}' : ''}'
          '. Os daqui de antes ficaram em $_oldHint',
        );
      }
      // What changed here still has to reach the other devices.
      if (wasDirty) {
        await _push(header);
      } else {
        await _setBase([...header.chain, header.rev]);
      }
      if (changed) {
        await CategoryHierarchy.refresh();
        SqliteDatabase.notifyChanged();
      }
      await _event(
        changed
            ? 'Recebido de ${describe(header)}'
            : 'Em dia com ${describe(header)}',
      );
      return changed;
    } finally {
      await remoteDb?.close();
      await baseDb?.close();
      for (final path in [remotePath, basePath]) {
        if (path != null) await SqliteDatabase.dropScratch(path);
      }
    }
  }

  /// Only the preferences that changed; returns whether any did.
  static Future<bool> _applyPreferences(
    Map<String, dynamic> current,
    Map<String, dynamic> merged,
  ) async {
    final prefs = ServiceConfig.sharedPreferences!;
    final changed = {
      for (final e in merged.entries)
        if (jsonEncode(current[e.key]) != jsonEncode(e.value)) e.key: e.value,
    };
    final removed = current.keys.where((k) => !merged.containsKey(k)).toList();
    if (changed.isNotEmpty) {
      await PreferencesBackupService.restorePreferences(prefs, changed);
    }
    for (final key in removed) {
      await prefs.remove(key);
    }
    return changed.isNotEmpty || removed.isNotEmpty;
  }

  // ---------------------------------------------------------------------------
  // The user's decisions

  /// Saves folder and password. Returns an error for the page to show when the
  /// folder already has a snapshot this password cannot open.
  static Future<String?> configure({
    required String path,
    String? uri,
    required String newPassword,
  }) async {
    final prefs = ServiceConfig.sharedPreferences!;
    final previous = (folderPath, folderUri, password);
    await prefs.setString(_folderPathKey, path);
    await prefs.setString(_folderUriKey, uri ?? '');
    // The folder instead of the server: this device leaves it.
    await prefs.remove(_serverKey);
    try {
      await Secrets.write(Secrets.syncToken, null);
    } on StateError {
      // No vault: no token there.
    }
    _resetStore();
    await _setPassword(newPassword);
    try {
      final remote = await _remote();
      if (remote != null) {
        final key = await _keyFor(remote.salt, remote.iterations);
        await compute(openSnapshot, remote.openWith(key));
      }
    } catch (e, st) {
      _logger.handle(e, st, 'Could not open the snapshot with this password');
      await prefs.setString(_folderPathKey, previous.$1 ?? '');
      await prefs.setString(_folderUriKey, previous.$2 ?? '');
      await _setPassword(previous.$3);
      return 'Essa senha não abre o arquivo que já está na pasta.';
    }
    await check();
    return null;
  }

  /// The address the build brings (`--dart-define=AUPP_SERVER=...`), to fill
  /// the field in; empty when it brings none.
  static const builtInServer = String.fromEnvironment('AUPP_SERVER');

  /// Sets up the sync server with this device's [token] and the space key
  /// ([newPassword]). Returns an error for the page to show, and keeps what
  /// was set up before, when the server refuses the token, cannot be reached,
  /// or already has a file this key cannot open.
  static Future<String?> configureServer({
    required String url,
    required String token,
    required String newPassword,
    bool sync = true,
  }) async {
    if (!Secrets.available) return 'Sem cofre de senhas no sistema.';
    if (newPassword.length < 20) {
      return 'Use a chave gerada (pelo menos 20 caracteres).';
    }
    final prefs = ServiceConfig.sharedPreferences!;
    final previous = (server, Secrets.cached(Secrets.syncToken), password);
    Future<void> restore() async {
      if (previous.$1 == null) {
        await prefs.remove(_serverKey);
      } else {
        await prefs.setString(_serverKey, previous.$1!);
      }
      try {
        await Secrets.write(Secrets.syncToken, previous.$2);
      } on StateError {
        // Nothing to put back.
      }
      await _setPassword(previous.$3);
      _resetStore();
    }

    try {
      await Secrets.write(Secrets.syncToken, token.trim());
    } on StateError {
      return 'Sem cofre de senhas no sistema.';
    }
    await prefs.setString(_serverKey, url.trim());
    await _setPassword(newPassword);
    _resetStore();
    try {
      final remote = await _remote();
      if (remote != null) {
        final key = await _keyFor(remote.salt, remote.iterations);
        await compute(openSnapshot, remote.openWith(key));
      }
    } on SyncDenied {
      await restore();
      return 'Servidor recusou o token.';
    } on IOException catch (e, st) {
      _logger.handle(e, st, 'Could not reach the sync server');
      await restore();
      return 'Sem conexão com o servidor.';
    } on TimeoutException {
      await restore();
      return 'Sem conexão com o servidor.';
    } catch (e, st) {
      _logger.handle(e, st, 'Could not open the snapshot with this key');
      await restore();
      return 'Essa chave não abre o arquivo que já está no servidor.';
    }
    if (sync) await check();
    return null;
  }

  static const _userKey = 'servidorUsuario';
  static const _scopesKey = 'servidorEscopos';

  /// Who logged in on this device ([login]); null with a token typed by hand
  /// or no server.
  static String? get user => _string(_userKey);

  /// What the login lets this device use (spaces, and "dinzo" for the
  /// bridge).
  static List<String> get scopes =>
      ServiceConfig.sharedPreferences?.getStringList(_scopesKey) ?? const [];

  /// Logged in (or set up with a token): the server's address and a token.
  static bool get signedIn =>
      server != null && Secrets.cached(Secrets.syncToken) != null;

  /// Logs in on the server at [url] as [user]: the password becomes, here,
  /// the login key (sent) and the key that opens each space's key (never
  /// sent); the server gives a session and the wrapped keys. The first time,
  /// this install keeps those spaces ([joinSpaces]); after, the keys are
  /// renewed. Returns an error for the screen, with nothing changed.
  /// Waits for every space's sync running now: the Dinzo and the extensions
  /// start only after it, so they never write over data arriving.
  static Future<void> whenIdle() async {
    while (true) {
      final running = [
        for (final state in _states.values)
          if (state.running != null) state.running!,
      ];
      if (running.isEmpty) return;
      await Future.wait(running.map((f) => f.catchError((_) {})));
    }
  }

  /// The step the login is in, for the screen that waits on it.
  static final loginStep = ValueNotifier<String?>(null);

  static Future<String?> login({
    required String url,
    required String user,
    required String password,
    bool? wipeOthers,
  }) async {
    try {
      return await _login(url, user, password, wipeOthers);
    } finally {
      loginStep.value = null;
    }
  }

  static Future<String?> _login(
    String url,
    String user,
    String password,
    bool? wipeOthers,
  ) async {
    final address = url.trim().replaceAll(RegExp(r'/+$'), '');
    final name = user.trim().toLowerCase();
    if (address.isEmpty || name.isEmpty || password.isEmpty) {
      return 'Preencha endereço, usuário e senha.';
    }
    loginStep.value = 'Conferindo a senha…';
    final derived = await compute(_deriveLogin, (user: name, password: password));
    final http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$address/v1/login'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'user': name,
              'auth': derived.auth,
              'device': AppPlatform.isWeb ? 'web' : 'app',
            }),
          )
          .timeout(const Duration(seconds: 30));
    } on Exception catch (e, st) {
      _logger.handle(e, st, 'Login failed');
      return 'Sem conexão com o servidor.';
    }
    if (res.statusCode == 401) return 'Usuário ou senha errados.';
    if (res.statusCode == 429) return 'Muitas tentativas: espere um minuto.';
    if (res.statusCode != 200) return 'O servidor respondeu ${res.statusCode}.';
    final String token;
    final List<String> scopes;
    final Map keysIn;
    try {
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      token = body['token'] as String;
      scopes = (body['scopes'] as List).cast<String>();
      keysIn = body['keys'] as Map;
    } catch (e, st) {
      _logger.handle(e, st, 'Unexpected login answer');
      return 'O servidor respondeu algo inesperado.';
    }
    final keys = <String, String>{};
    try {
      for (final MapEntry(:key, :value) in keysIn.entries) {
        keys[key as String] = LoginKeys.unwrapSpaceKey(
          derived.wrap,
          value as String,
          user: name,
          space: key,
        );
      }
    } catch (e, st) {
      _logger.handle(e, st, 'A space key did not open');
      return 'Não consegui abrir as chaves deste usuário.';
    }
    if (keys.isEmpty) return 'Este usuário não tem nenhum banco.';
    loginStep.value = 'Trazendo os seus dados do servidor…';
    // Someone else's data here (an expired session, a "Sair" on a device
    // that keeps it): the browser forgets it before; a device refuses.
    final owner = ServiceConfig.sharedPreferences!.getString(_dataOwnerKey);
    final others = spacesChosen &&
        ((owner != null && owner != name) || !Spaces.here.any(keys.containsKey));
    if (others) {
      if (!(wipeOthers ?? AppPlatform.isWeb)) {
        return 'Este aparelho tem os dados de ${owner ?? 'outra pessoa'}: '
            'entre com esse usuário.';
      }
      await _wipeLocal();
    }
    // What the login allows (the Dinzo through the server) holds from now,
    // before the data comes: the app is usable while it arrives.
    final prefs = ServiceConfig.sharedPreferences!;
    await prefs.setStringList(_scopesKey, scopes);
    await prefs.setBool(PreferencesKeys.dinzoBridge, scopes.contains('dinzo'));
    final error = spacesChosen
        ? await _renewLogin(address, token, keys)
        : await joinSpaces(url: address, token: token, keys: keys);
    if (error != null) {
      await prefs.remove(_scopesKey);
      await prefs.remove(PreferencesKeys.dinzoBridge);
      return error;
    }
    await prefs.setString(_userKey, name);
    await prefs.setString(_dataOwnerKey, name);
    return null;
  }

  /// A new login on an install that chose its spaces already: a new token
  /// and the keys of the spaces it has.
  static Future<String?> _renewLogin(
    String url,
    String token,
    Map<String, String> keys,
  ) async {
    // The user's spaces this device lacks come too (a device of the owner
    // that never had her database): pulled from the server.
    final missing = [
      for (final space in keys.keys)
        if (!Spaces.here.contains(space)) space,
    ];
    if (missing.isNotEmpty) await Spaces.setHere([...Spaces.here, ...missing]);
    var configured = 0;
    for (final space in Spaces.here) {
      final key = keys[space];
      if (key == null) continue;
      final error = await Spaces.runInSpace(
        space,
        () => configureServer(url: url, token: token, newPassword: key, sync: false),
      );
      if (error != null) return error;
      configured++;
    }
    if (configured == 0) return 'Nenhum banco deste aparelho é deste usuário.';
    await _holdLocalData();
    await check();
    return null;
  }

  /// Who the data on this device belongs to: kept after "Sair" on a device,
  /// so another login there is refused instead of showing it.
  static const _dataOwnerKey = 'donoDosDados';

  /// Something of some space here still waits to be sent.
  static bool get _anyDirty {
    final prefs = ServiceConfig.sharedPreferences;
    return Spaces.here.any(
      (space) =>
          prefs?.getBool(space == Spaces.home ? 'hybridSyncDirty' : 'hybridSyncDirty@$space') ==
          true,
    );
  }

  static String get _awaitingKey => _scoped('servidorAguardandoEnvio');

  static bool get _awaiting =>
      ServiceConfig.sharedPreferences?.getBool(_awaitingKey) ?? false;

  /// The spaces whose data is on this device and not on the server, waiting
  /// for the person to send them ([uploadLocal]).
  static List<String> get awaitingUpload {
    final prefs = ServiceConfig.sharedPreferences;
    return [
      for (final space in Spaces.here)
        if (prefs?.getBool(
              space == Spaces.home
                  ? 'servidorAguardandoEnvio'
                  : 'servidorAguardandoEnvio@$space',
            ) ==
            true)
          space,
    ];
  }

  /// After a login: each space that has data here and none on the server
  /// waits; nothing is sent by itself.
  static Future<void> _holdLocalData() async {
    for (final space in Spaces.here) {
      await Spaces.runInSpace(space, () async {
        try {
          if (await _remote() == null && !await _localIsEmpty()) {
            await ServiceConfig.sharedPreferences!.setBool(_awaitingKey, true);
          }
        } catch (e, st) {
          _logger.handle(e, st, 'Could not look at the server');
        }
      });
    }
  }

  /// Sends this device's data to the server, for the spaces waiting
  /// ([awaitingUpload]). Returns an error when one did not arrive.
  static Future<String?> uploadLocal() async {
    final spaces = awaitingUpload;
    for (final space in spaces) {
      await Spaces.runInSpace(
        space,
        () => ServiceConfig.sharedPreferences!.remove(_awaitingKey),
      );
    }
    await check();
    for (final space in spaces) {
      final there = await Spaces.runInSpace(space, () async {
        try {
          return await _remote() != null;
        } catch (_) {
          return false;
        }
      });
      if (!there) {
        await Spaces.runInSpace(
          space,
          () => ServiceConfig.sharedPreferences!.setBool(_awaitingKey, true),
        );
        return 'Não consegui enviar: confira a conexão e tente de novo.';
      }
    }
    return null;
  }

  /// After sending to the server: the folder (Syncthing) is no longer used
  /// and its file goes, so the old copy is not picked up again by mistake.
  /// The data on this device stays (it is what works offline).
  static Future<void> retireFolder() async {
    final path = folderPath;
    final uri = folderUri;
    if (path != null || uri != null) {
      try {
        await FolderStore(path: path ?? '', uri: uri).delete(fileName);
      } catch (e, st) {
        _logger.handle(e, st, 'Could not delete the folder file');
      }
    }
    final prefs = ServiceConfig.sharedPreferences!;
    await prefs.remove(_folderPathKey);
    await prefs.remove(_folderUriKey);
  }

  /// Leaves the server: the session ends there, and token and keys go from
  /// this device. In the browser the local data goes too (a browser may be
  /// someone else's), so what was not sent is sent first; when it cannot be,
  /// nothing happens and the screen asks ([force] to go anyway). A device
  /// keeps its data. Returns that question, or null when it left.
  static Future<String?> logout({bool force = false}) async {
    if (AppPlatform.isWeb && !force) {
      await flush();
      if (_anyDirty) {
        return 'Há lançamentos que ainda não foram enviados: '
            'sair agora apaga eles deste navegador.';
      }
    }
    final url = server;
    final token = Secrets.cached(Secrets.syncToken);
    if (url != null && token != null) {
      try {
        await http
            .post(Uri.parse('$url/v1/logout'), headers: {'Authorization': 'Bearer $token'})
            .timeout(const Duration(seconds: 15));
      } on Exception catch (e, st) {
        _logger.handle(e, st, 'Logout did not reach the server');
      }
    }
    await disable();
    final prefs = ServiceConfig.sharedPreferences!;
    await prefs.remove(_userKey);
    await prefs.remove(_scopesKey);
    if (AppPlatform.isWeb) {
      await _wipeLocal();
      await DemoMode.leaveAndRestart();
    }
    return null;
  }

  /// Forgets this install's data: every space's database, the caches and
  /// sync state, the vault, the choice of spaces. The browser's way out.
  static Future<void> _wipeLocal() async {
    final dir = await SqliteDatabase.getDatabaseDirectory();
    final files = [for (final space in Spaces.here) join(dir, Spaces.fileOf(space))];
    await disable();
    await SqliteDatabase.closeAll();
    await LocalBlobs.closeForTesting();
    for (final file in files) {
      await databaseFactory.deleteDatabase(file);
    }
    if (AppPlatform.isWeb) {
      await databaseFactory.deleteDatabase('/aupp/files.db');
      // Scratch copies a closed tab may have left (whole plain databases).
      for (final name in ['envio', 'recebido', 'remoto', 'base']) {
        await databaseFactory.deleteDatabase('/aupp/tmp/$name.db');
      }
    }
    await Secrets.clearAll();
    final prefs = ServiceConfig.sharedPreferences!;
    if (AppPlatform.isWeb) {
      await prefs.clear();
    } else {
      for (final key in [_spacesChosenKey, _userKey, _scopesKey, _dataOwnerKey]) {
        await prefs.remove(key);
      }
      await Spaces.setHere([People.mainId]);
      await Spaces.setActive(People.mainId);
    }
    _states.clear();
  }

  /// The spaces this device's token may use, for the first sync's choice.
  static Future<List<String>> serverSpaces(String url, String token) =>
      CloudStore.spaces(url.trim(), token.trim());

  static const _spacesChosenKey = 'espacosEscolhidos';

  /// The spaces of this install were chosen (or it has data that syncs
  /// already): the choice happens only once.
  static bool get spacesChosen {
    final prefs = ServiceConfig.sharedPreferences;
    return prefs?.getBool(_spacesChosenKey) == true ||
        Spaces.here.length > 1 ||
        (prefs?.getStringList('hybridSyncChain') ?? const []).isNotEmpty;
  }

  /// First sync of a new install: it keeps the spaces of [keys] (the first
  /// is its home and the one shown), each opened with its key, and pulls
  /// them. Nothing changes and nothing is sent when one fails; returns the
  /// error for the page.
  static Future<String?> joinSpaces({
    required String url,
    required String token,
    required Map<String, String> keys,
    bool? onlyExisting,
  }) async {
    if (spacesChosen) return 'Esta instalação já escolheu de quem é.';
    // The browser only joins data that exists.
    final existing = onlyExisting ?? AppPlatform.isWeb;
    if (keys.isEmpty) return 'Escolha pelo menos uma pessoa.';
    final before = Spaces.here;
    // The owner's space is home wherever it is: only home carries this
    // device's preferences (people, companies, the Dinzo's settings).
    final chosen = [
      if (keys.containsKey(People.mainId)) People.mainId,
      for (final space in keys.keys)
        if (space != People.mainId) space,
    ];
    Future<void> undo() async {
      await HybridSync.disable();
      await SqliteDatabase.closeAll();
      await Spaces.setHere(before);
      await Spaces.setActive(before.first);
    }

    await SqliteDatabase.closeAll();
    await Spaces.setHere(chosen);
    await Spaces.setActive(chosen.first);
    _states.clear();
    for (final space in chosen) {
      await Spaces.runInSpace(space, () => _setPassword(keys[space]));
    }
    for (final space in chosen) {
      // Each key opens its file first; nothing syncs until all did.
      final error = await Spaces.runInSpace(
        space,
        () => configureServer(
          url: url,
          token: token,
          newPassword: keys[space]!,
          sync: false,
        ),
      );
      if (error != null) {
        await undo();
        return error;
      }
      // The browser only joins data that exists: an empty browser must never
      // be the first file of someone's space.
      if (existing &&
          await Spaces.runInSpace(space, () async => await _remote() == null)) {
        await undo();
        return 'Ainda não há dados deste usuário no servidor: '
            'sincronize primeiro pelo computador.';
      }
    }
    await ServiceConfig.sharedPreferences!.setBool(_spacesChosenKey, true);
    await _holdLocalData();
    await check();
    return null;
  }

  /// The key of [space] on this device, if it has one.
  static String? keyOf(String space) =>
      Spaces.zone == space ? password : _keyIn(space);

  static String? _keyIn(String space) => Secrets.cached(
    space == Spaces.home ? Secrets.syncKey : '${Secrets.syncKey}@$space',
  );

  /// Gives [space] its key on this device (her database on the owner's
  /// install, after the split). Refused, keeping what was there, when it
  /// does not open the space's file on the server.
  static Future<String?> setSpaceKey(String space, String key) =>
      Spaces.runInSpace(space, () async {
        if (!Secrets.available) return 'Sem cofre de senhas no sistema.';
        if (key.trim().length < 20) {
          return 'Use a chave gerada (pelo menos 20 caracteres).';
        }
        final previous = password;
        await _setPassword(key.trim());
        _resetStore();
        try {
          final remote = await _remote();
          if (remote != null) {
            final opened = await _keyFor(remote.salt, remote.iterations);
            await compute(openSnapshot, remote.openWith(opened));
          }
        } on SyncDenied {
          await _setPassword(previous);
          return 'Servidor recusou o acesso a essa pessoa.';
        } on IOException {
          await _setPassword(previous);
          return 'Sem conexão com o servidor.';
        } on TimeoutException {
          await _setPassword(previous);
          return 'Sem conexão com o servidor.';
        } catch (e, st) {
          _logger.handle(e, st, 'Could not open the snapshot with this key');
          await _setPassword(previous);
          return 'Essa chave não abre o arquivo que já está no servidor.';
        }
        if (enabled && !_s.denied) await _serialized(allowRestart: true);
        return null;
      });

  static void _resetStore() {
    _s.cloud?.close();
    _s.cloud = null;
    _s.denied = false;
    _s.remoteEtag = null;
  }

  /// The home space's data as this device last shared it (its last base),
  /// or null when it never synced.
  static Future<Uint8List?> homeBase() => Spaces.runInSpace(Spaces.home, () async {
    final chain = _chain;
    if (chain.isEmpty) return null;
    final file = await _baseFile(chain.last, '.db');
    return await file.exists() ? file.readAsBytes() : null;
  });

  /// Called after the home space took in another device's data: rows of a
  /// person already split off may have come back with it.
  static Future<void> Function()? onHomeMerged;

  /// Starts the current space's history at [rev] with its data as it is
  /// now: two devices that made the same data (the split into spaces) join
  /// from there instead of asking which one to keep. Sent on the next sync.
  ///
  /// [base] is what this device last shared of it (made from the home
  /// space's last base): what changed here since then still goes as a
  /// change. Without it, the data as it is now.
  static Future<void> startSpaceFrom(String rev, {Uint8List? base}) async {
    if (base != null) {
      await _saveBase(rev, base, '{}');
    } else {
      final now = await SqliteDatabase.databaseBytes();
      if (now == null) return;
      await _saveBase(rev, now, '{}');
    }
    final prefs = ServiceConfig.sharedPreferences!;
    await prefs.setStringList(_chainKey, [rev]);
    await prefs.setBool(_dirtyKey, true);
  }

  static Future<void> disable() async {
    await _eachSpace(_disableSpace);
    final prefs = ServiceConfig.sharedPreferences!;
    await prefs.remove(_serverKey);
    try {
      await Secrets.write(Secrets.syncToken, null);
    } on StateError {
      // No vault: nothing there.
    }
    _states.clear();
  }

  static Future<void> _disableSpace() async {
    _s.pushTimer?.cancel();
    final prefs = ServiceConfig.sharedPreferences!;
    for (final key in [
      _folderPathKey,
      _folderUriKey,
      _passwordKey,
      _chainKey,
      _dirtyKey,
      _prefsHashKey,
      _applyPendingKey,
      _lastEventKey,
      _restorePendingKey,
      _restoreOldPendingKey,
      _backupDayKey,
      _lastEditKey,
    ]) {
      await prefs.remove(key);
    }
    for (final name in await LocalBlobs.list('$_baseFolder/')) {
      if (!name.substring(_baseFolder.length + 1).contains('/')) {
        await LocalBlobs.delete(name);
      }
    }
    _show(conflict, null);
    _show(incoming, null);
    _show(readOnly, null);
    lastEvent.value = null;
    try {
      await Secrets.write(_keptName, null);
    } on StateError {
      // No vault: nothing kept there.
    }
    await _setPassword(null);
    _resetStore();
    _s.key = null;
    _s.keySalt = null;
    _s.keyPassword = null;
    _s.keyIterations = null;
  }

  /// This device's data goes to the folder; what was there stays as `.old`
  /// in the folder, still encrypted.
  static Future<void> keepLocal() async {
    if (readOnly.value != null) return;
    await _serializedAction(() async {
      final text = await _readRemote();
      final remote = text == null ? null : SealedSnapshot.parse(text);
      if (text != null) await _write(remoteOldName, text);
      _show(conflict, null);
      _show(incoming, null);
      await _push(remote?.header);
      if (remote != null) {
        await _logDecision(
          'Manteve os dados daqui sobre os de ${describe(remote.header)}, '
          'que ficaram em $remoteOldName',
        );
      }
    });
  }

  /// The folder's data replaces this device's (which stays as `.old`).
  static Future<void> useRemote() async {
    await _serializedAction(() async {
      _show(conflict, null);
      _show(incoming, null);
      final remote = await _remote();
      if (remote == null) return;
      // In now, with the app open: the screens reload.
      await Future.wait([DinzoAutoSync.whenIdle(), SyncExtensions.whenIdle()]);
      await _moving(SyncTransfer.down, () => _apply(remote));
      await SpacePrefs.load();
      // What came is not a change of this device's to send back.
      await AutomaticWrites.runMerge(() async => SqliteDatabase.notifyChanged());
      SqliteDatabase.forScreens(() => dataArrived.value++);
    });
  }

  /// Back to what this device kept as `.old`, at the next start.
  static Future<void> restoreOld() async {
    await ServiceConfig.sharedPreferences!.setBool(_restoreOldPendingKey, true);
    await _restartWhenIdle();
  }

  /// Back to what the folder kept as `.old`, at the next start.
  static Future<void> restoreRemoteOld() async {
    await ServiceConfig.sharedPreferences!.setString(
      _restorePendingKey,
      remoteOldName,
    );
    await _restartWhenIdle();
  }

  /// Whether the folder has a `.old`.
  static Future<bool> hasRemoteOld() async =>
      enabled && (await _listNames()).contains(remoteOldName);

  // ---------------------------------------------------------------------------
  // The monthly check

  static String get _checkKey => _scoped('hybridSyncConferencia');
  static String get _leftoverKey => _scoped('hybridSyncSobras');

  static String _monthKey(DateTime at) =>
      '${at.year}-${at.month.toString().padLeft(2, '0')}';

  /// When each space was last checked whole, for the settings ("2026-12").
  static String? lastCheck() => ServiceConfig.sharedPreferences?.getString(_checkKey);

  /// Once a month on each device, or when asked ([force]): the data is
  /// fetched again whole from the server, every piece, put together and
  /// compared row by row with this device's. Any difference goes to the
  /// history: it is how a gap in sending only what changed shows up. Pieces
  /// no index uses any more leave the server, only those already unused at
  /// the check before (a device may be sending new ones right now).
  /// Returns the differences found.
  static Future<List<String>> monthlyCheck({bool force = false}) async {
    final found = <String>[];
    await _eachSpace(() async {
      if (!enabled || _s.denied || readOnly.value != null) return;
      final prefs = ServiceConfig.sharedPreferences!;
      final month = _monthKey(clock());
      if (!force && prefs.getString(_checkKey) == month) return;
      // In step first: what is here goes, what is there comes.
      await _serialized(allowRestart: false);
      await _serializedAction(() async {
        if (_dirty) return; // Not sent yet (no network): next time.
        final remote = await _remote();
        if (remote == null || _chain.isEmpty || _chain.last != remote.header.rev) {
          return;
        }
        final there = await _moving(
          SyncTransfer.down,
          () => _contentOf(remote, fresh: true),
        );
        final here = await SqliteDatabase.databaseBytes();
        if (here == null) return;
        final differences = await compareDatabases(here, there.database);
        final who = _isHome ? '' : ' (${Spaces.current})';
        if (differences.isEmpty) {
          _logger.info('Conferência mensal$who: igual ao servidor');
        } else {
          for (final line in differences) {
            _logger.warning('Conferência mensal$who: $line');
          }
          found.addAll(differences);
          await _logDecision(
            'Conferência mensal$who: ${differences.length} '
            '${differences.length == 1 ? 'diferença' : 'diferenças'} com o '
            'servidor: ${differences.take(20).join('; ')}'
            '${differences.length > 20 ? '; e mais ${differences.length - 20}' : ''}',
          );
        }
        if (remote.header.payload == payloadManifest) {
          final used = (await _manifestOf(remote)).pieces.values.toSet();
          final unused = [
            for (final name in await _listNames())
              if (name.startsWith('c-') && !used.contains(name)) name,
          ];
          final before = (prefs.getStringList(_leftoverKey) ?? const []).toSet();
          for (final name in unused.where(before.contains)) {
            await _delete(name);
          }
          await prefs.setStringList(_leftoverKey, [
            for (final name in unused)
              if (!before.contains(name)) name,
          ]);
          final kept = '$_baseFolder/pedacos/';
          for (final blob in await LocalBlobs.list(kept)) {
            if (!used.contains(blob.substring(kept.length))) {
              await LocalBlobs.delete(blob);
            }
          }
        }
        await prefs.setString(_checkKey, month);
      });
    });
    return found;
  }

  static Future<void> _serializedAction(Future<void> Function() body) async {
    await _s.running;
    final running = body();
    _s.running = running;
    try {
      await running;
    } catch (e, st) {
      _logger.handle(e, st, 'Hybrid sync action failed');
      await _event('Falhou: $e');
    } finally {
      _s.running = null;
    }
  }
}

({String auth, Uint8List wrap}) _deriveLogin(({String user, String password}) r) =>
    LoginKeys.derive(r.user, r.password);
