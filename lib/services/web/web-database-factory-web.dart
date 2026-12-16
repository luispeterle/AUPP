import 'package:sqflite_common/sqlite_api.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

/// sqlite in wasm, in a shared worker: every tab writes the same database.
DatabaseFactory webDatabaseFactory() => databaseFactoryFfiWeb;
