import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aupp/demo/demo-mode.dart';
import 'package:aupp/services/app-platform.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// What the app keeps beside the database: caches, the sync's bases and
/// safety copies. Files in the support folder on a device; a table of their
/// own database in the browser, which has no files. Names may hold `/`
/// (a folder on a device).
class LocalBlobs {
  LocalBlobs._();

  /// Tests of the browser's way set this.
  static bool? tableForTesting;

  static bool get _inTable => tableForTesting ?? AppPlatform.isWeb;

  static Database? _table;

  static Future<Database> _db() async {
    final open = _table;
    if (open != null && open.isOpen) return open;
    final path = _inTable && !AppPlatform.isWeb
        ? p.join((await DemoMode.supportDirectory()).path, 'blobs.db')
        : DemoMode.active
        ? '/aupp/demo-files.db'
        : '/aupp/files.db';
    return _table = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => db.execute(
          'CREATE TABLE files (name TEXT PRIMARY KEY, data BLOB NOT NULL, '
          'modified INTEGER NOT NULL)',
        ),
      ),
    );
  }

  static Future<File> _file(String name) async =>
      File(p.join((await DemoMode.supportDirectory()).path, name));

  static Future<Uint8List?> read(String name) async {
    if (_inTable) {
      final rows = await (await _db()).query(
        'files',
        columns: ['data'],
        where: 'name = ?',
        whereArgs: [name],
      );
      return rows.isEmpty ? null : rows.single['data'] as Uint8List;
    }
    final file = await _file(name);
    return await file.exists() ? file.readAsBytes() : null;
  }

  static Future<String?> readText(String name) async {
    final bytes = await read(name);
    return bytes == null ? null : utf8.decode(bytes);
  }

  /// Replaces [name] whole: a reader never sees half of it.
  static Future<void> write(String name, Uint8List data) async {
    if (_inTable) {
      await (await _db()).insert('files', {
        'name': name,
        'data': data,
        'modified': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return;
    }
    final file = await _file(name);
    await file.parent.create(recursive: true);
    final partial = File('${file.path}.tmp');
    await partial.writeAsBytes(data, flush: true);
    await partial.rename(file.path);
  }

  static Future<void> writeText(String name, String text) =>
      write(name, Uint8List.fromList(utf8.encode(text)));

  static Future<bool> exists(String name) async {
    if (_inTable) {
      return (await (await _db()).query(
        'files',
        columns: ['name'],
        where: 'name = ?',
        whereArgs: [name],
      )).isNotEmpty;
    }
    return (await _file(name)).exists();
  }

  static Future<void> delete(String name) async {
    if (_inTable) {
      await (await _db()).delete('files', where: 'name = ?', whereArgs: [name]);
      return;
    }
    final file = await _file(name);
    if (await file.exists()) await file.delete();
  }

  /// The names starting with [prefix], newest first.
  static Future<List<String>> list(String prefix) async {
    if (_inTable) {
      return [
        for (final row in await (await _db()).query(
          'files',
          columns: ['name'],
          where: 'substr(name, 1, ?) = ?',
          whereArgs: [prefix.length, prefix],
          orderBy: 'modified DESC',
        ))
          row['name'] as String,
      ];
    }
    final base = (await DemoMode.supportDirectory()).path;
    final folder = Directory(p.join(base, p.dirname('${prefix}x')));
    if (!await folder.exists()) return const [];
    final found = <(String, DateTime)>[];
    await for (final entry in folder.list()) {
      if (entry is! File) continue;
      final name = p.relative(entry.path, from: base).replaceAll(r'\', '/');
      if (name.startsWith(prefix) && !name.endsWith('.tmp')) {
        found.add((name, (await entry.stat()).modified));
      }
    }
    found.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final f in found) f.$1];
  }

  static Future<void> closeForTesting() async {
    await _table?.close();
    _table = null;
    tableForTesting = null;
  }
}

/// A file of [LocalBlobs] with the part of [File]'s API the caches use, so
/// a cache that wrote `File(join(support, name))` works in the browser too.
/// On a device it is that same file.
class BlobFile {
  final String name;

  const BlobFile(this.name);

  String get path => name;

  Future<bool> exists() => LocalBlobs.exists(name);

  Future<String> readAsString() async =>
      await LocalBlobs.readText(name) ??
      (throw FileSystemException('Não existe', name));

  Future<List<String>> readAsLines() async =>
      const LineSplitter().convert(await readAsString());

  Future<Uint8List> readAsBytes() async =>
      await LocalBlobs.read(name) ??
      (throw FileSystemException('Não existe', name));

  Future<int> length() async => (await LocalBlobs.read(name))?.length ?? 0;

  Future<BlobFile> writeAsString(
    String text, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    final before = mode == FileMode.append
        ? await LocalBlobs.readText(name) ?? ''
        : '';
    await LocalBlobs.writeText(name, '$before$text');
    return this;
  }

  Future<BlobFile> writeAsBytes(List<int> bytes, {bool flush = false}) async {
    await LocalBlobs.write(name, Uint8List.fromList(bytes));
    return this;
  }

  Future<void> delete() => LocalBlobs.delete(name);
}
