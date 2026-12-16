import 'package:aupp/helpers/datetime-utility-functions.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/recurrent-record-pattern.dart';
import 'package:timezone/timezone.dart' as tz;

/// The models from the database rows, the same for the local file and the
/// home server (which answers with the same rows).

/// A record row joined with its category (`m.*, c.name, c.color…`).
Record recordFromRow(Map<String, Object?> row) {
  final map = Map<String, dynamic>.from(row);
  map['category'] = Category.fromNullableMap(map);
  return Record.fromMap(map);
}

/// A recurrent pattern row joined with its category.
RecurrentRecordPattern patternFromRow(Map<String, Object?> row) {
  final map = Map<String, dynamic>.from(row);
  map['category'] = Category.fromNullableMap(map);
  return RecurrentRecordPattern.fromMap(map);
}

/// The stored (UTC) bounds of a local interval, a day wider each side: each
/// record's own time zone decides at the end ([inLocalInterval]).
({int fromUnix, int toUnix}) intervalBounds(DateTime from, DateTime to) => (
  fromUnix: from
      .subtract(const Duration(days: 1))
      .toUtc()
      .millisecondsSinceEpoch,
  toUnix: to.add(const Duration(days: 1)).toUtc().millisecondsSinceEpoch,
);

/// The records whose local date and time (in their own time zone) fall in
/// [from]..[to].
List<Record> inLocalInterval(
  List<Record> records,
  DateTime from,
  DateTime to,
) => records.where((record) {
  final local = tz.TZDateTime.from(
    record.utcDateTime,
    getLocation(record.timeZoneName!),
  );
  final date = DateTime(
    local.year,
    local.month,
    local.day,
    local.hour,
    local.minute,
  );
  return !date.isBefore(from) && !date.isAfter(to);
}).toList();
