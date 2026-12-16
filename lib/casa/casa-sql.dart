import 'package:aupp/casa/casa-client.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:sqflite/sqflite.dart';

/// The database of the current space for code that writes its own SQL: the
/// home server's ([CasaSql]) in the home server mode, else the local file.
Future<Database> spaceSqlDatabase() async => CasaClient.instance != null
    ? CasaSql.current
    : (await SqliteDatabase.instance.database)!;

/// [spaceSqlDatabase] without waiting: null when the local file is not open.
Database? get spaceOpenHandle =>
    CasaClient.instance != null ? CasaSql.current : SqliteDatabase.openHandle;

const _unavailable = 'Não disponível com o servidor de casa';

String _or(ConflictAlgorithm? c) => switch (c) {
  null => '',
  ConflictAlgorithm.rollback => ' OR ROLLBACK',
  ConflictAlgorithm.abort => ' OR ABORT',
  ConflictAlgorithm.fail => ' OR FAIL',
  ConflictAlgorithm.ignore => ' OR IGNORE',
  ConflictAlgorithm.replace => ' OR REPLACE',
};

/// One statement and its arguments.
typedef _Sql = ({String sql, List<Object?> args});

_Sql _insert(String table, Map<String, Object?> values, ConflictAlgorithm? c) =>
    (
      sql:
          'INSERT${_or(c)} INTO $table (${values.keys.join(', ')}) '
          'VALUES (${List.filled(values.length, '?').join(', ')})',
      args: values.values.toList(),
    );

_Sql _update(
  String table,
  Map<String, Object?> values,
  String? where,
  List<Object?>? whereArgs,
  ConflictAlgorithm? c,
) => (
  sql:
      'UPDATE${_or(c)} $table SET ${values.keys.map((k) => '$k = ?').join(', ')}'
      '${where == null ? '' : ' WHERE $where'}',
  args: [...values.values, ...?whereArgs],
);

_Sql _delete(String table, String? where, List<Object?>? whereArgs) => (
  sql: 'DELETE FROM $table${where == null ? '' : ' WHERE $where'}',
  args: [...?whereArgs],
);

/// sqflite's [Database], each call a request to the home server on [space]'s
/// database: for the code that still writes its own SQL (it moves to the
/// server with the logic around it). A transaction, a cursor and the like
/// are not available ([UnsupportedError]).
class CasaSql implements Database {
  /// One per space: what keeps things per database (the space
  /// preferences' cache) finds the same one.
  factory CasaSql.forSpace(String space) =>
      _bySpace.putIfAbsent(space, () => CasaSql._(space));

  CasaSql._(this.space);

  final String space;

  static final _bySpace = <String, CasaSql>{};

  /// The one of [Spaces.current].
  static CasaSql get current => CasaSql.forSpace(Spaces.current);

  Future<Object?> _call(String method, Map<String, Object?> args) =>
      CasaClient.instance!.call(space, method, args);

  Future<Map<String, Object?>> _run(_Sql s) async => Map<String, Object?>.from(
    await _call('sql.executar', {'sql': s.sql, 'args': s.args}) as Map,
  );

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async => [
    for (final r in await _call('sql.consultar', {
      'sql': sql,
      'args': arguments ?? const [],
    }) as List)
      Map<String, Object?>.from(r as Map),
  ];

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) => rawQuery(
    [
      'SELECT${distinct == true ? ' DISTINCT' : ''} ${columns?.join(', ') ?? '*'} FROM $table',
      if (where != null) 'WHERE $where',
      if (groupBy != null) 'GROUP BY $groupBy',
      if (having != null) 'HAVING $having',
      if (orderBy != null) 'ORDER BY $orderBy',
      if (limit != null) 'LIMIT $limit',
      if (offset != null) 'OFFSET $offset',
    ].join(' '),
    whereArgs,
  );

  @override
  Future<int> rawInsert(String sql, [List<Object?>? arguments]) async =>
      (await _run((sql: sql, args: arguments ?? const [])))['lastId'] as int;

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async =>
      (await _run(_insert(table, values, conflictAlgorithm)))['lastId'] as int;

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) async =>
      (await _run((sql: sql, args: arguments ?? const [])))['changes'] as int;

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) async =>
      (await _run(
            _update(table, values, where, whereArgs, conflictAlgorithm),
          ))['changes']
          as int;

  @override
  Future<int> rawDelete(String sql, [List<Object?>? arguments]) =>
      rawUpdate(sql, arguments);

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async => (await _run(_delete(table, where, whereArgs)))['changes'] as int;

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) =>
      _run((sql: sql, args: arguments ?? const []));

  @override
  Batch batch() => _CasaBatch(this);

  @override
  Database get database => this;

  @override
  bool get isOpen => true;

  @override
  String get path => 'casa:$space';

  @override
  Future<void> close() async {}

  @override
  Future<T> transaction<T>(
    Future<T> Function(Transaction txn) action, {
    bool? exclusive,
  }) async => throw UnsupportedError(_unavailable);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError(_unavailable);
}

/// The batch: what it gathers goes as one `sql.lote`, all or nothing.
class _CasaBatch implements Batch {
  _CasaBatch(this._db);

  final CasaSql _db;
  final _ops = <_Sql>[];

  /// What each result is: an insert's id, else how many rows changed.
  final _isInsert = <bool>[];

  void _add(_Sql s, {bool insert = false}) {
    _ops.add(s);
    _isInsert.add(insert);
  }

  @override
  Future<List<Object?>> commit({
    bool? exclusive,
    bool? noResult,
    bool? continueOnError,
  }) async {
    final answers = await _db._call('sql.lote', {
      'ops': [
        for (final o in _ops) {'sql': o.sql, 'args': o.args},
      ],
    }) as List;
    if (noResult == true) return const [];
    return [
      for (var i = 0; i < answers.length; i++)
        (answers[i] as Map)[_isInsert[i] ? 'lastId' : 'changes'],
    ];
  }

  @override
  Future<List<Object?>> apply({bool? noResult, bool? continueOnError}) =>
      commit(noResult: noResult, continueOnError: continueOnError);

  @override
  int get length => _ops.length;

  @override
  void rawInsert(String sql, [List<Object?>? arguments]) =>
      _add((sql: sql, args: arguments ?? const []), insert: true);

  @override
  void insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) => _add(_insert(table, values, conflictAlgorithm), insert: true);

  @override
  void rawUpdate(String sql, [List<Object?>? arguments]) =>
      _add((sql: sql, args: arguments ?? const []));

  @override
  void update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) => _add(_update(table, values, where, whereArgs, conflictAlgorithm));

  @override
  void rawDelete(String sql, [List<Object?>? arguments]) =>
      rawUpdate(sql, arguments);

  @override
  void delete(String table, {String? where, List<Object?>? whereArgs}) =>
      _add(_delete(table, where, whereArgs));

  @override
  void execute(String sql, [List<Object?>? arguments]) =>
      rawUpdate(sql, arguments);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError(_unavailable);
}
