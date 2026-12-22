enum DinzoAutoSyncState { running, applied, needsReview, failed }

/// What an automatic sync ([SyncExtension]) is doing or did, for its pill
/// on the Extrato and its notification.
class DinzoAutoSyncStatus {
  final DinzoAutoSyncState state;
  final String message;

  /// What came in, one line per record (sync history lines), for the
  /// notification.
  final List<String> details;

  /// Progress of a running sync, when it is countable (investment positions).
  final int? done;
  final int? total;

  const DinzoAutoSyncStatus(
    this.state,
    this.message, {
    this.details = const [],
    this.done,
    this.total,
  });
}
