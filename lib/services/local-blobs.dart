import 'package:path_provider/path_provider.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aupp/services/app-platform.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// The caches the app keeps on the device: files in the support folder; a
/// table of their own database in the browser, which has no files. Names
/// may hold `/` (a folder on a device).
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
        ? p.join((await getApplicationSupportDirectory()).path, 'blobs.db')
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
      File(p.join((await getApplicationSupportDirectory()).path, name));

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

  Future<BlobFile> writeAsString(String text) async {
    await LocalBlobs.writeText(name, text);
    return this;
  }
}
