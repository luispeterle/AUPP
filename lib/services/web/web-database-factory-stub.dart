import 'package:sqflite_common/sqlite_api.dart';

/// Only the browser has one.
DatabaseFactory webDatabaseFactory() =>
    throw UnsupportedError('Só no navegador');
