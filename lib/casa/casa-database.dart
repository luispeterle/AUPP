import 'package:aupp/casa/casa-client.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record-tag-association.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/recurrent-record-pattern.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/records/refund-link.dart';
import 'package:aupp/services/database/database-interface.dart';
import 'package:aupp/services/database/exceptions.dart';
import 'package:aupp/services/database/row-models.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:uuid/uuid.dart';

/// The database of the current space: the home server's when this install
/// uses one ([CasaClient.instance]), else the local file.
DatabaseInterface get spaceDatabase => CasaClient.instance != null
    ? CasaDatabase.current
    : SqliteDatabase.instance;

/// Makes [tags] exist with no record using them, in the current space.
Future<void> addStandaloneTagsHere(Iterable<String> tags) =>
    CasaClient.instance != null
    ? CasaDatabase.current.addStandaloneTags(tags)
    : SqliteDatabase.instance.addStandaloneTags(tags);

/// A space's database on the home server: each method is a request with the
/// same name, answered with the same rows the local file gives.
class CasaDatabase implements DatabaseInterface {
  factory CasaDatabase.forSpace(String space) =>
      _bySpace.putIfAbsent(space, () => CasaDatabase._(space));

  CasaDatabase._(this.space);

  final String space;

  static final _bySpace = <String, CasaDatabase>{};

  /// The database of [Spaces.current].
  static CasaDatabase get current => CasaDatabase.forSpace(Spaces.current);

  Future<Object?> _call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    try {
      return await CasaClient.instance!.call(space, method, args);
    } on CasaError catch (e) {
      if (e.code == 'ja_existe') throw ElementAlreadyExists();
      rethrow;
    }
  }

  Future<List<Map<String, Object?>>> _rows(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => [
    for (final r in await _call(method, args) as List)
      Map<String, Object?>.from(r as Map),
  ];

  Future<Map<String, Object?>?> _row(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    final r = await _call(method, args);
    return r == null ? null : Map<String, Object?>.from(r as Map);
  }

  Future<List<String>> _texts(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => [for (final t in await _call(method, args) as List) t as String];

  /// A record as the server writes it: its row without the id (a new one)
  /// and its tags.
  static Map<String, Object?> _newRecord(Record r) => {
    'record': r.toMap()..['id'] = null,
    'tags': r.tags.toList(),
  };

  // Categories

  @override
  Future<List<Category?>> getAllCategories() async => [
    for (final r in await _rows('getAllCategories')) Category.fromMap(r),
  ];

  @override
  Future<List<Category?>> getCategoriesByType(
    CategoryType categoryType,
  ) async => [
    for (final r in await _rows('getCategoriesByType', {
      'categoryType': categoryType.index,
    }))
      Category.fromMap(r),
  ];

  @override
  Future<Category?> getCategory(
    String categoryName,
    CategoryType categoryType,
  ) async {
    final r = await _row('getCategory', {
      'categoryName': categoryName,
      'categoryType': categoryType.index,
    });
    return r == null ? null : Category.fromMap(r);
  }

  @override
  Future<int> addCategory(Category? category) async =>
      await _call('addCategory', {'category': category!.toMap()}) as int;

  /// The category exists after this ([SqliteDatabase.ensureCategory]).
  Future<void> ensureCategory(Category category) =>
      _call('ensureCategory', {'category': category.toMap()});

  @override
  Future<int> updateCategory(
    String? existingCategoryName,
    CategoryType? existingCategoryType,
    Category? updatedCategory,
  ) async => await _call('updateCategory', {
    'existingCategoryName': existingCategoryName,
    'existingCategoryType': existingCategoryType!.index,
    'updatedCategory': updatedCategory!.toMap(),
  }) as int;

  @override
  Future<void> deleteCategory(String? name, CategoryType? categoryType) =>
      _call('deleteCategory', {
        'name': name,
        'categoryType': categoryType!.index,
      });

  @override
  Future<void> archiveCategory(
    String categoryName,
    CategoryType categoryType,
    bool isArchived,
  ) => _call('archiveCategory', {
    'categoryName': categoryName,
    'categoryType': categoryType.index,
    'isArchived': isArchived,
  });

  @override
  Future<void> resetCategoryOrderIndexes(List<Category> orderedCategories) =>
      _call('resetCategoryOrderIndexes', {
        'orderedCategories': [
          for (final c in orderedCategories)
            {'name': c.name, 'category_type': c.categoryType!.index},
        ],
      });

  // Records

  @override
  Future<Record?> getRecordById(int id) async {
    final r = await _row('getRecordById', {'id': id});
    return r == null ? null : recordFromRow(r);
  }

  /// A refund being deleted comes off its expense, and an expense being
  /// deleted lets its refunds go ([RefundLink.forget]), before the delete.
  Future<void> _releaseRefunds(List<int> ids) async {
    for (final id in ids) {
      final record = await getRecordById(id);
      if (record?.refundLink != null) await RefundLink.forget(record!);
    }
  }

  @override
  Future<void> deleteRecordById(int? id) async {
    await _releaseRefunds([id!]);
    await _call('deleteRecordById', {'id': id});
  }

  @override
  Future<void> deleteRecordsInBatch(List<int> ids) async {
    if (ids.isEmpty) return;
    await _releaseRefunds(ids);
    await _call('deleteRecordsInBatch', {'ids': ids});
  }

  @override
  Future<int> addRecord(Record? record) async => await _call('addRecord', {
    ..._newRecord(record!),
    'category': record.category?.toMap(),
  }) as int;

  Future<void> _batch(String method, List<Record?> records) async {
    for (final r in records) {
      r?.id = null;
    }
    await _call(method, {
      'records': [
        for (final r in records)
          if (r != null) _newRecord(r),
      ],
    });
  }

  @override
  Future<void> addRecordsInBatch(List<Record?> records) =>
      _batch('addRecordsInBatch', records);

  @override
  Future<void> addRecordsInBatchNoDuplicateCheck(List<Record?> records) =>
      _batch('addRecordsInBatchNoDuplicateCheck', records);

  @override
  Future<int?> updateRecordById(int? recordId, Record? newRecord) async {
    final map = newRecord!.toMap();
    map['id'] ??= recordId;
    return await _call('updateRecordById', {
      'id': recordId,
      'record': map,
      'tags': newRecord.tags.toList(),
    }) as int;
  }

  @override
  Future<void> updateRecordWalletInBatch(List<int> ids, int? walletId) =>
      _call('updateRecordWalletInBatch', {'ids': ids, 'walletId': walletId});

  @override
  Future<void> duplicateRecordsInBatch(List<int> ids) =>
      _call('duplicateRecordsInBatch', {'ids': ids});

  @override
  Future<DateTime?> getDateTimeFirstRecord() async {
    final r = await _row('getDateTimeFirstRecord');
    return r == null ? null : recordFromRow(r).utcDateTime;
  }

  @override
  Future<List<Record?>> getAllRecords() async => [
    for (final r in await _rows('getAllRecords')) recordFromRow(r),
  ];

  @override
  Future<int> getCountRecords() async => await _call('getCountRecords') as int;

  @override
  Future<List<Record?>> getAllRecordsInInterval(
    DateTime? from,
    DateTime? to,
  ) async {
    final (:fromUnix, :toUnix) = intervalBounds(from!, to!);
    final rows = await _rows('getAllRecordsInInterval', {
      'fromUnix': fromUnix,
      'toUnix': toUnix,
    });
    return inLocalInterval([for (final r in rows) recordFromRow(r)], from, to);
  }

  @override
  Future<Record?> getMatchingRecord(Record? record) async {
    final r = await _row('getMatchingRecord', {
      'datetime': record!.utcDateTime.millisecondsSinceEpoch,
      'value': record.value,
      'title': record.title,
      'categoryName': record.category?.name,
      'categoryType': record.category?.categoryType?.index,
    });
    return r == null ? null : recordFromRow(r);
  }

  @override
  Future<void> deleteFutureRecordsByPatternId(
    String recurrentPatternId,
    DateTime startingTime,
  ) => _call('deleteFutureRecordsByPatternId', {
    'recurrentPatternId': recurrentPatternId,
    'startingDate': startingTime.millisecondsSinceEpoch,
  });

  @override
  Future<List<String>> suggestedRecordTitles(
    String search,
    String categoryName,
  ) => _texts('suggestedRecordTitles', {
    'search': search,
    'categoryName': categoryName,
  });

  // Tags

  @override
  Future<List<String>> getTagsForRecord(int recordId) =>
      _texts('getTagsForRecord', {'recordId': recordId});

  @override
  Future<Set<String>> getAllTags() async =>
      (await _texts('getAllTags')).toSet();

  @override
  Future<Set<String>> getRecentlyUsedTags() async =>
      (await _texts('getRecentlyUsedTags')).toSet();

  @override
  Future<Set<String>> getMostUsedTagsForCategory(
    String categoryName,
    CategoryType categoryType,
  ) async => (await _texts('getMostUsedTagsForCategory', {
    'categoryName': categoryName,
    'categoryType': categoryType.index,
  })).toSet();

  /// Makes [tags] exist with no record using them ([SqliteDatabase.addStandaloneTags]).
  Future<void> addStandaloneTags(Iterable<String> tags) =>
      _call('addStandaloneTags', {'tags': tags.toList()});

  @override
  Future<List<Map<String, dynamic>>> getAggregatedRecordsByTagInInterval(
    DateTime? from,
    DateTime? to,
  ) async {
    final (:fromUnix, :toUnix) = intervalBounds(from!, to!);
    return [
      for (final r in await _rows('getAggregatedRecordsByTagInInterval', {
        'fromUnix': fromUnix,
        'toUnix': toUnix,
      }))
        Map<String, dynamic>.from(r),
    ];
  }

  @override
  Future<List<RecordTagAssociation>> getAllRecordTagAssociations() async => [
    for (final r in await _rows('getAllRecordTagAssociations'))
      RecordTagAssociation.fromMap(r),
  ];

  @override
  Future<void> renameTag(String old, String newTag) =>
      _call('renameTag', {'old': old, 'newTag': newTag});

  @override
  Future<void> deleteTag(String tagToDelete) =>
      _call('deleteTag', {'tagToDelete': tagToDelete});

  // Recurrent patterns

  @override
  Future<List<RecurrentRecordPattern>> getRecurrentRecordPatterns() async => [
    for (final r in await _rows('getRecurrentRecordPatterns'))
      patternFromRow(r),
  ];

  @override
  Future<RecurrentRecordPattern?> getRecurrentRecordPattern(
    String? recurrentPatternId,
  ) async {
    final r = await _row('getRecurrentRecordPattern', {
      'id': recurrentPatternId,
    });
    return r == null ? null : patternFromRow(r);
  }

  @override
  Future<void> addRecurrentRecordPattern(RecurrentRecordPattern recordPattern) {
    recordPattern.id ??= const Uuid().v4();
    return _call('addRecurrentRecordPattern', {
      'pattern': recordPattern.toMap(),
    });
  }

  @override
  Future<void> deleteRecurrentRecordPatternById(String? recurrentPatternId) =>
      _call('deleteRecurrentRecordPatternById', {'id': recurrentPatternId});

  @override
  Future<List<String>> getEstimateLinks() => _texts('getEstimateLinks');

  @override
  Future<void> updateRecordPatternById(
    String? recurrentPatternId,
    RecurrentRecordPattern pattern,
  ) => _call('updateRecordPatternById', {
    'id': recurrentPatternId,
    'pattern': pattern.toMap(),
  });

  // Wallets

  Future<List<Wallet>> _wallets(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => [for (final r in await _rows(method, args)) Wallet.fromMap(r)];

  Future<Wallet?> _wallet(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    final r = await _row(method, args);
    return r == null ? null : Wallet.fromMap(r);
  }

  @override
  Future<List<Wallet>> getAllWallets() => _wallets('getAllWallets');

  @override
  Future<List<Wallet>> getWalletsBalanceAsOf(DateTime asOfDate) => _wallets(
    'getWalletsBalanceAsOf',
    {'asOfUnix': asOfDate.toUtc().millisecondsSinceEpoch},
  );

  @override
  Future<Wallet?> getWalletById(int id) => _wallet('getWalletById', {'id': id});

  @override
  Future<Wallet?> getWalletByName(String name) =>
      _wallet('getWalletByName', {'name': name});

  @override
  Future<int> addWallet(Wallet wallet) async =>
      await _call('addWallet', {'wallet': wallet.toMap()}) as int;

  @override
  Future<void> updateWallet(int id, Wallet wallet) =>
      _call('updateWallet', {'id': id, 'wallet': wallet.toMap()});

  @override
  Future<void> deleteWalletAndRecords(int id) =>
      _call('deleteWalletAndRecords', {'id': id});

  @override
  Future<void> moveRecordsToWallet(int fromId, int toId) =>
      _call('moveRecordsToWallet', {'fromId': fromId, 'toId': toId});

  @override
  Future<void> archiveWallet(int id, bool isArchived) =>
      _call('archiveWallet', {'id': id, 'isArchived': isArchived});

  @override
  Future<void> setDefaultWallet(int id) =>
      _call('setDefaultWallet', {'id': id});

  @override
  Future<void> setPredefinedWallet(int id) =>
      _call('setPredefinedWallet', {'id': id});

  @override
  Future<Wallet?> getPredefinedWallet() => _wallet('getPredefinedWallet');

  @override
  Future<Wallet?> getDefaultWallet({String? person}) => _wallet(
    'getDefaultWallet',
    {'owner': person == null || person == People.mainPerson ? null : person},
  );

  @override
  Future<void> resetWalletOrderIndexes(List<Wallet> ordered) =>
      _call('resetWalletOrderIndexes', {
        'ordered': [for (final w in ordered) w.id],
      });

  @override
  Future<void> deleteDatabase() =>
      _call('deleteDatabase', {'confirmar': 'APAGAR'});
}
