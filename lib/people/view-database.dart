import 'package:aupp/casa/casa-database.dart';
import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record-tag-association.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/recurrent-record-pattern.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/services/database/database-interface.dart';
import 'package:aupp/services/database/sqlite-database.dart';

import 'combined-database.dart';
import 'spaces.dart';

/// The database of the view, chosen on every call: the person's own
/// ([SqliteDatabase], which follows [Spaces.current]) or, together, all of
/// them read only ([CombinedDatabase]). Screens and services keep this one
/// object, so a screen made in one view never reads or writes another.
class ViewDatabase implements DatabaseInterface {
  ViewDatabase._();

  static final instance = ViewDatabase._();

  DatabaseInterface get _db =>
      Spaces.together ? CombinedDatabase.instance : spaceDatabase;

  @override
  Future<List<Category?>> getAllCategories() =>
      _db.getAllCategories();

  @override
  Future<List<Category?>> getCategoriesByType(CategoryType categoryType) =>
      _db.getCategoriesByType(categoryType);

  @override
  Future<Category?> getCategory(String categoryName, CategoryType categoryType) =>
      _db.getCategory(categoryName, categoryType);

  @override
  Future<int> addCategory(Category? category) =>
      _db.addCategory(category);

  @override
  Future<int> updateCategory(String? existingCategoryName, CategoryType? existingCategoryType, Category? updatedCategory) =>
      _db.updateCategory(existingCategoryName, existingCategoryType, updatedCategory);

  @override
  Future<void> deleteCategory(String? name, CategoryType? categoryType) =>
      _db.deleteCategory(name, categoryType);

  @override
  Future<void> archiveCategory( String categoryName, CategoryType categoryType, bool isArchived) =>
      _db.archiveCategory(categoryName, categoryType, isArchived);

  @override
  Future<void> resetCategoryOrderIndexes(List<Category> orderedCategories) =>
      _db.resetCategoryOrderIndexes(orderedCategories);

  @override
  Future<Record?> getRecordById(int id) =>
      _db.getRecordById(id);

  @override
  Future<void> deleteRecordById(int? id) =>
      _db.deleteRecordById(id);

  @override
  Future<void> deleteRecordsInBatch(List<int> ids) =>
      _db.deleteRecordsInBatch(ids);

  @override
  Future<int> addRecord(Record? record) =>
      _db.addRecord(record);

  @override
  Future<void> addRecordsInBatch(List<Record?> records) =>
      _db.addRecordsInBatch(records);

  @override
  Future<void> addRecordsInBatchNoDuplicateCheck(List<Record?> records) =>
      _db.addRecordsInBatchNoDuplicateCheck(records);

  @override
  Future<int?> updateRecordById(int? recordId, Record? newRecord) =>
      _db.updateRecordById(recordId, newRecord);

  @override
  Future<void> updateRecordWalletInBatch(List<int> ids, int? walletId) =>
      _db.updateRecordWalletInBatch(ids, walletId);

  @override
  Future<void> duplicateRecordsInBatch(List<int> ids) =>
      _db.duplicateRecordsInBatch(ids);

  @override
  Future<DateTime?> getDateTimeFirstRecord() =>
      _db.getDateTimeFirstRecord();

  @override
  Future<List<Record?>> getAllRecords() =>
      _db.getAllRecords();

  @override
  Future<int> getCountRecords() =>
      _db.getCountRecords();

  @override
  Future<List<Record?>> getAllRecordsInInterval(DateTime? from, DateTime? to) =>
      _db.getAllRecordsInInterval(from, to);

  @override
  Future<Record?> getMatchingRecord(Record? record) =>
      _db.getMatchingRecord(record);

  @override
  Future<void> deleteFutureRecordsByPatternId( String recurrentPatternId, DateTime startingTime) =>
      _db.deleteFutureRecordsByPatternId(recurrentPatternId, startingTime);

  @override
  Future<List<String>> suggestedRecordTitles( String search, String categoryName) =>
      _db.suggestedRecordTitles(search, categoryName);

  @override
  Future<List<String>> getTagsForRecord(int recordId) =>
      _db.getTagsForRecord(recordId);

  @override
  Future<Set<String>> getAllTags() =>
      _db.getAllTags();

  @override
  Future<Set<String>> getRecentlyUsedTags() =>
      _db.getRecentlyUsedTags();

  @override
  Future<Set<String>> getMostUsedTagsForCategory( String categoryName, CategoryType categoryType) =>
      _db.getMostUsedTagsForCategory(categoryName, categoryType);

  @override
  Future<List<Map<String, dynamic>>> getAggregatedRecordsByTagInInterval( DateTime? from, DateTime? to) =>
      _db.getAggregatedRecordsByTagInInterval(from, to);

  @override
  Future<List<RecordTagAssociation>> getAllRecordTagAssociations() =>
      _db.getAllRecordTagAssociations();

  @override
  Future<void> renameTag(String old, String newTag) =>
      _db.renameTag(old, newTag);

  @override
  Future<void> deleteTag(String tagToDelete) =>
      _db.deleteTag(tagToDelete);

  @override
  Future<List<RecurrentRecordPattern>> getRecurrentRecordPatterns() =>
      _db.getRecurrentRecordPatterns();

  @override
  Future<RecurrentRecordPattern?> getRecurrentRecordPattern( String? recurrentPatternId) =>
      _db.getRecurrentRecordPattern(recurrentPatternId);

  @override
  Future<void> addRecurrentRecordPattern(RecurrentRecordPattern recordPattern) =>
      _db.addRecurrentRecordPattern(recordPattern);

  @override
  Future<void> deleteRecurrentRecordPatternById(String? recurrentPatternId) =>
      _db.deleteRecurrentRecordPatternById(recurrentPatternId);

  @override
  Future<List<String>> getEstimateLinks() =>
      _db.getEstimateLinks();

  @override
  Future<void> updateRecordPatternById( String? recurrentPatternId, RecurrentRecordPattern pattern) =>
      _db.updateRecordPatternById(recurrentPatternId, pattern);

  @override
  Future<List<Wallet>> getAllWallets() =>
      _db.getAllWallets();

  @override
  Future<List<Wallet>> getWalletsBalanceAsOf(DateTime asOfDate) =>
      _db.getWalletsBalanceAsOf(asOfDate);

  @override
  Future<Wallet?> getWalletById(int id) =>
      _db.getWalletById(id);

  @override
  Future<Wallet?> getWalletByName(String name) =>
      _db.getWalletByName(name);

  @override
  Future<int> addWallet(Wallet wallet) =>
      _db.addWallet(wallet);

  @override
  Future<void> updateWallet(int id, Wallet wallet) =>
      _db.updateWallet(id, wallet);

  @override
  Future<void> deleteWalletAndRecords(int id) =>
      _db.deleteWalletAndRecords(id);

  @override
  Future<void> moveRecordsToWallet(int fromId, int toId) =>
      _db.moveRecordsToWallet(fromId, toId);

  @override
  Future<void> archiveWallet(int id, bool isArchived) =>
      _db.archiveWallet(id, isArchived);

  @override
  Future<void> setDefaultWallet(int id) =>
      _db.setDefaultWallet(id);

  @override
  Future<void> setPredefinedWallet(int id) =>
      _db.setPredefinedWallet(id);

  @override
  Future<Wallet?> getPredefinedWallet() =>
      _db.getPredefinedWallet();

  @override
  Future<Wallet?> getDefaultWallet({String? person}) =>
      _db.getDefaultWallet(person: person);

  @override
  Future<void> resetWalletOrderIndexes(List<Wallet> ordered) =>
      _db.resetWalletOrderIndexes(ordered);

  @override
  Future<void> deleteDatabase() =>
      _db.deleteDatabase();
}
