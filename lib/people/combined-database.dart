import 'package:aupp/api/api-database.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record-tag-association.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/recurrent-record-pattern.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/services/database/database-interface.dart';

import 'spaces.dart';

/// "Juntos": every person's database read as one, to look at only. The ids
/// of the space at index `i` of [Spaces.here] are moved by `i × [_step]`
/// (records, wallets and what points at them), so they never collide; an id
/// read here finds its space again. Every write fails: nothing is written
/// in this view.
class CombinedDatabase implements DatabaseInterface {
  CombinedDatabase._();

  static final instance = CombinedDatabase._();

  static const _step = 1000000000;

  static Never _readOnly() => throw StateError('Juntos é só para consultar');

  static List<String> get _spaces => Spaces.here;

  /// [read] in each space, with its index.
  static Future<List<T>> _each<T>(
    Future<T> Function(int index, DatabaseInterface db) read,
  ) async => [
    for (var i = 0; i < _spaces.length; i++)
      await Spaces.runInSpace(_spaces[i], () => read(i, ApiDatabase.current)),
  ];

  static int? _out(int? id, int index) =>
      id == null ? null : id + index * _step;

  /// The space of a combined id and its own id there.
  static (String, int) _in(int id) =>
      (_spaces[(id ~/ _step).clamp(0, _spaces.length - 1)], id % _step);

  static Record? _record(Record? r, int i) {
    if (r == null) return null;
    r.id = _out(r.id, i);
    r.walletId = _out(r.walletId, i);
    r.transferWalletId = _out(r.transferWalletId, i);
    return r;
  }

  static Wallet _wallet(Wallet w, int i) {
    w.id = _out(w.id, i);
    return w;
  }

  static RecurrentRecordPattern _pattern(RecurrentRecordPattern p, int i) {
    p.walletId = _out(p.walletId, i);
    p.transferWalletId = _out(p.transferWalletId, i);
    return p;
  }

  static Future<T> _at<T>(
    int id,
    Future<T> Function(int own, DatabaseInterface db) read,
  ) {
    final (space, own) = _in(id);
    return Spaces.runInSpace(space, () => read(own, ApiDatabase.current));
  }

  /// [record] of [space], with the ids it has in this view.
  static Record inView(Record record, String space) =>
      _record(record, _spaces.indexOf(space).clamp(0, _spaces.length - 1))!;

  static int _indexOf(int id) => (id ~/ _step).clamp(0, _spaces.length - 1);

  // Categories: the same names in every space; each one once.
  @override
  Future<List<Category?>> getAllCategories() async {
    final seen = <String>{};
    return [
      for (final list in await _each((_, db) => db.getAllCategories()))
        for (final c in list)
          if (c != null && seen.add('${c.name}|${c.categoryType}')) c,
    ];
  }

  @override
  Future<List<Category?>> getCategoriesByType(CategoryType categoryType) async {
    final seen = <String>{};
    return [
      for (final list in await _each(
        (_, db) => db.getCategoriesByType(categoryType),
      ))
        for (final c in list)
          if (c != null && seen.add(c.name ?? '')) c,
    ];
  }

  @override
  Future<Category?> getCategory(
    String categoryName,
    CategoryType categoryType,
  ) async {
    for (final c in await _each(
      (_, db) => db.getCategory(categoryName, categoryType),
    )) {
      if (c != null) return c;
    }
    return null;
  }

  // Records.
  @override
  Future<Record?> getRecordById(int id) => _at(
    id,
    (own, db) async => _record(await db.getRecordById(own), _indexOf(id)),
  );

  @override
  Future<DateTime?> getDateTimeFirstRecord() async {
    DateTime? first;
    for (final d in await _each((_, db) => db.getDateTimeFirstRecord())) {
      if (d != null && (first == null || d.isBefore(first))) first = d;
    }
    return first;
  }

  @override
  Future<List<Record?>> getAllRecords() async => [
    for (final (i, list) in (await _each(
      (i, db) async => (i, await db.getAllRecords()),
    )))
      for (final r in list) _record(r, i),
  ];

  @override
  Future<int> getCountRecords() async =>
      (await _each((_, db) => db.getCountRecords()))
          .fold<int>(0, (a, b) => a + b);

  @override
  Future<List<Record?>> getAllRecordsInInterval(
    DateTime? from,
    DateTime? to,
  ) async => [
    for (final (i, list) in (await _each(
      (i, db) async => (i, await db.getAllRecordsInInterval(from, to)),
    )))
      for (final r in list) _record(r, i),
  ];

  @override
  Future<Record?> getMatchingRecord(Record? record) async => null;

  @override
  Future<List<String>> suggestedRecordTitles(
    String search,
    String categoryName,
  ) async => {
    for (final list in await _each(
      (_, db) => db.suggestedRecordTitles(search, categoryName),
    ))
      ...list,
  }.toList();

  @override
  Future<List<String>> getTagsForRecord(int recordId) =>
      _at(recordId, (own, db) => db.getTagsForRecord(own));

  @override
  Future<Set<String>> getAllTags() async => {
    for (final set in await _each((_, db) => db.getAllTags())) ...set,
  };

  @override
  Future<Set<String>> getRecentlyUsedTags() async => {
    for (final set in await _each((_, db) => db.getRecentlyUsedTags())) ...set,
  };

  @override
  Future<Set<String>> getMostUsedTagsForCategory(
    String categoryName,
    CategoryType categoryType,
  ) async => {
    for (final set in await _each(
      (_, db) => db.getMostUsedTagsForCategory(categoryName, categoryType),
    ))
      ...set,
  };

  @override
  Future<List<Map<String, dynamic>>> getAggregatedRecordsByTagInInterval(
    DateTime? from,
    DateTime? to,
  ) async {
    final sums = <String, num>{};
    for (final rows in await _each(
      (_, db) => db.getAggregatedRecordsByTagInInterval(from, to),
    )) {
      for (final row in rows) {
        final key = '${row['key']}';
        sums[key] = (sums[key] ?? 0) + ((row['value'] as num?) ?? 0);
      }
    }
    return [
      for (final e
          in sums.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
        {'key': e.key, 'value': e.value},
    ];
  }

  @override
  Future<List<RecordTagAssociation>> getAllRecordTagAssociations() async => [
    for (final (i, list) in (await _each(
      (i, db) async => (i, await db.getAllRecordTagAssociations()),
    )))
      for (final a in list)
        RecordTagAssociation(
          recordId: _out(a.recordId, i)!,
          tagName: a.tagName,
        ),
  ];

  // Recurrences.
  @override
  Future<List<RecurrentRecordPattern>> getRecurrentRecordPatterns() async => [
    for (final (i, list) in (await _each(
      (i, db) async => (i, await db.getRecurrentRecordPatterns()),
    )))
      for (final p in list) _pattern(p, i),
  ];

  @override
  Future<RecurrentRecordPattern?> getRecurrentRecordPattern(
    String? recurrentPatternId,
  ) async {
    for (final (i, p) in await _each(
      (i, db) async =>
          (i, await db.getRecurrentRecordPattern(recurrentPatternId)),
    )) {
      if (p != null) return _pattern(p, i);
    }
    return null;
  }

  @override
  Future<List<String>> getEstimateLinks() async => [
    for (final list in await _each((_, db) => db.getEstimateLinks())) ...list,
  ];

  // Wallets.
  @override
  Future<List<Wallet>> getAllWallets() async => [
    for (final (i, list) in (await _each(
      (i, db) async => (i, await db.getAllWallets()),
    )))
      for (final w in list) _wallet(w, i),
  ];

  @override
  Future<List<Wallet>> getWalletsBalanceAsOf(DateTime asOfDate) async => [
    for (final (i, list) in (await _each(
      (i, db) async => (i, await db.getWalletsBalanceAsOf(asOfDate)),
    )))
      for (final w in list) _wallet(w, i),
  ];

  @override
  Future<Wallet?> getWalletById(int id) => _at(id, (own, db) async {
    final w = await db.getWalletById(own);
    return w == null ? null : _wallet(w, _indexOf(id));
  });

  @override
  Future<Wallet?> getWalletByName(String name) async {
    for (final (i, w) in await _each(
      (i, db) async => (i, await db.getWalletByName(name)),
    )) {
      if (w != null) return _wallet(w, i);
    }
    return null;
  }

  @override
  Future<Wallet?> getPredefinedWallet() async {
    final w = await Spaces.runInSpace(
      _spaces.first,
      () => ApiDatabase.current.getPredefinedWallet(),
    );
    return w == null ? null : _wallet(w, 0);
  }

  @override
  Future<Wallet?> getDefaultWallet({String? person}) async {
    final w = await Spaces.runInSpace(
      _spaces.first,
      () => ApiDatabase.current.getDefaultWallet(),
    );
    return w == null ? null : _wallet(w, 0);
  }

  // Writes: none here.
  @override
  Future<int> addCategory(Category? category) => _readOnly();
  @override
  Future<int> updateCategory(
    String? existingCategoryName,
    CategoryType? existingCategoryType,
    Category? updatedCategory,
  ) => _readOnly();
  @override
  Future<void> deleteCategory(String? name, CategoryType? categoryType) =>
      _readOnly();
  @override
  Future<void> archiveCategory(
    String categoryName,
    CategoryType categoryType,
    bool isArchived,
  ) => _readOnly();
  @override
  Future<void> resetCategoryOrderIndexes(List<Category> orderedCategories) =>
      _readOnly();
  @override
  Future<void> deleteRecordById(int? id) => _readOnly();
  @override
  Future<void> deleteRecordsInBatch(List<int> ids) => _readOnly();
  @override
  Future<int> addRecord(Record? record) => _readOnly();
  @override
  Future<void> addRecordsInBatch(List<Record?> records) => _readOnly();
  @override
  Future<void> addRecordsInBatchNoDuplicateCheck(List<Record?> records) =>
      _readOnly();
  @override
  Future<int?> updateRecordById(int? recordId, Record? newRecord) =>
      _readOnly();
  @override
  Future<void> updateRecordWalletInBatch(List<int> ids, int? walletId) =>
      _readOnly();
  @override
  Future<void> duplicateRecordsInBatch(List<int> ids) => _readOnly();
  @override
  Future<void> deleteFutureRecordsByPatternId(
    String recurrentPatternId,
    DateTime startingTime,
  ) => _readOnly();
  @override
  Future<void> renameTag(String old, String newTag) => _readOnly();
  @override
  Future<void> deleteTag(String tagToDelete) => _readOnly();
  @override
  Future<void> addRecurrentRecordPattern(
    RecurrentRecordPattern recordPattern,
  ) => _readOnly();
  @override
  Future<void> deleteRecurrentRecordPatternById(String? recurrentPatternId) =>
      _readOnly();
  @override
  Future<void> updateRecordPatternById(
    String? recurrentPatternId,
    RecurrentRecordPattern pattern,
  ) => _readOnly();
  @override
  Future<int> addWallet(Wallet wallet) => _readOnly();
  @override
  Future<void> updateWallet(int id, Wallet wallet) => _readOnly();
  @override
  Future<void> deleteWalletAndRecords(int id) => _readOnly();
  @override
  Future<void> moveRecordsToWallet(int fromId, int toId) => _readOnly();
  @override
  Future<void> archiveWallet(int id, bool isArchived) => _readOnly();
  @override
  Future<void> setDefaultWallet(int id) => _readOnly();
  @override
  Future<void> setPredefinedWallet(int id) => _readOnly();
  @override
  Future<void> resetWalletOrderIndexes(List<Wallet> ordered) => _readOnly();
  @override
  Future<void> deleteDatabase() => _readOnly();
}
