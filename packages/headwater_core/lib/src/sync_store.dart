import 'package:meta/meta.dart';

import 'scope.dart';

/// Names one synchronized record.
@immutable
final class RecordRef {
  /// Creates a reference to the record [id] in [collection].
  const RecordRef(this.collection, this.id);

  /// The name of the collection.
  final String collection;

  /// The record's ID.
  final String id;

  @override
  bool operator ==(Object other) =>
      other is RecordRef && other.collection == collection && other.id == id;

  @override
  int get hashCode => Object.hash(collection, id);

  /// Leaves the ID out, because it can identify a person.
  @override
  String toString() => 'RecordRef($collection, ...)';
}

/// Where a saved write is.
enum OutboxStatus {
  /// Waiting to be sent, for the first time or again.
  waiting,

  /// Being sent.
  sending,

  /// The server accepted it.
  confirmed,

  /// The record was changed by someone else, and somebody has to decide.
  conflict,

  /// It may or may not have had an effect, and sending it again is not safe.
  uncertain,

  /// The server refused it. It had no effect.
  rejected,

  /// It was given up before it had an effect.
  discarded,

  /// Another write took its place.
  replaced;

  /// Whether the write still needs something to happen.
  bool get isOpen =>
      index <= sending.index || this == conflict || this == uncertain;
}

/// A record in a [DurableSyncStore].
@immutable
final class StoredRecord {
  /// Creates a record.
  const StoredRecord(
    this.ref, {
    this.accepted,
    this.revision,
    this.shown,
    this.isPending = false,
  });

  /// Which record this is.
  final RecordRef ref;

  /// The data the server last accepted, or `null` if there is none.
  final String? accepted;

  /// The server's revision of [accepted]. It stays after a removal.
  final int? revision;

  /// The data with the writes that are not answered yet, or `null` if the
  /// record is not there.
  final String? shown;

  /// Whether such writes affect the record.
  final bool isPending;
}

/// A write in a [DurableSyncStore].
@immutable
final class StoredEntry {
  /// Creates an entry.
  const StoredEntry({
    required this.id,
    required this.sequence,
    required this.status,
    required this.records,
    required this.createdAt,
    required this.changedAt,
    required this.body,
    this.shows = true,
    this.inOrder = true,
    this.after = const {},
    this.nextTryAt,
    this.lease,
    this.leaseUntil,
  });

  /// Identifies the write. The server receives the same ID each time.
  final String id;

  /// Its place among the writes of its scope.
  final int sequence;

  /// Where the write is.
  final OutboxStatus status;

  /// The records it changes.
  final Set<RecordRef> records;

  /// When it was made, in UTC.
  final DateTime createdAt;

  /// When [status] last changed, in UTC.
  final DateTime changedAt;

  /// Everything else, as text that only the sync engine reads.
  final String body;

  /// Whether its changes are still laid over the accepted data.
  final bool shows;

  /// Whether it must wait for earlier writes to the same records.
  final bool inOrder;

  /// The IDs of writes that must be confirmed first.
  final Set<String> after;

  /// When to try again, in UTC. `null` means as soon as possible.
  final DateTime? nextTryAt;

  /// Identifies the worker that is sending it.
  final String? lease;

  /// When another worker may take over, in UTC.
  final DateTime? leaseUntil;
}

/// How far a feed was read.
@immutable
final class StoredCheckpoint {
  /// Creates a checkpoint.
  const StoredCheckpoint({
    required this.version,
    this.cursor,
    this.isRebuilding = false,
    this.pulledAt,
  });

  /// The version of the feed that [cursor] belongs to.
  final int version;

  /// Where to go on. The server defines what it means.
  final String? cursor;

  /// Whether [cursor] belongs to a new copy that is still being collected.
  final bool isRebuilding;

  /// When everything had been read last, in UTC.
  final DateTime? pulledAt;

  @override
  bool operator ==(Object other) =>
      other is StoredCheckpoint &&
      other.version == version &&
      other.cursor == cursor &&
      other.isRebuilding == isRebuilding;

  @override
  int get hashCode => Object.hash(version, cursor, isRebuilding);
}

/// Keeps synchronized records and unsent writes.
///
/// Unlike the copies in a `CacheStore`, unsent writes cannot be loaded again. A
/// store must therefore never remove data that it cannot read. It throws, and
/// leaves everything as it is.
abstract interface class DurableSyncStore {
  /// Runs [action] on one consistent state.
  Future<R> read<R>(Future<R> Function(SyncReader reader) action);

  /// Runs [action] and saves all of its changes, or none if it throws.
  ///
  /// If the changes could not be saved because the store was in use, it can undo
  /// them and run [action] again. Only the last run counts, so [action] must not
  /// change anything else that a second run would repeat.
  ///
  /// Writes run one after another, also if they come from several isolates or
  /// processes that share the store. When this completes, the changes survive a
  /// crash of the app.
  Future<R> write<R>(Future<R> Function(SyncWriter writer) action);
}

/// Reads from a [DurableSyncStore]. Use it only inside the action it was passed
/// to.
abstract interface class SyncReader {
  /// Returns a record, or `null`.
  Future<StoredRecord?> record(DataScope scope, RecordRef ref);

  /// Returns all records of [collection], ordered by ID.
  Future<List<StoredRecord>> records(DataScope scope, String collection);

  /// Returns a write, or `null`.
  Future<StoredEntry?> entry(DataScope scope, String id);

  /// Returns the writes that match, in order. Without [statuses] or [shows],
  /// these do not matter.
  Future<List<StoredEntry>> entries(
    DataScope scope, {
    Set<OutboxStatus>? statuses,
    bool? shows,
  });

  /// Returns the writes to [ref] that have [StoredEntry.shows], in order.
  Future<List<StoredEntry>> entriesOn(DataScope scope, RecordRef ref);

  /// Returns the writes that wait for [id], in order.
  Future<List<StoredEntry>> entriesAfter(DataScope scope, String id);

  /// Returns at most [limit] writes that can be sent now, in order.
  ///
  /// These are [OutboxStatus.waiting] and:
  ///
  /// - their [StoredEntry.nextTryAt] is `null`, not after [now], or after
  ///   [latest], which means that the device's clock was changed
  /// - every write in [StoredEntry.after] is confirmed or no longer stored
  /// - no write to one of their records is being sent
  /// - no earlier write to one of their records is waiting, a
  ///   [OutboxStatus.conflict] or [OutboxStatus.uncertain]. Without
  ///   [StoredEntry.inOrder], this matters only for records that the server does
  ///   not have, so whose [StoredRecord.accepted] is `null`
  Future<List<StoredEntry>> ready(
    DataScope scope, {
    required DateTime now,
    required DateTime latest,
    required int limit,
  });

  /// Returns the first time after [now] at which a write can be tried again or
  /// a lease ends, or `null`.
  Future<DateTime?> nextTime(DataScope scope, DateTime now);

  /// Counts the writes by status.
  Future<Map<OutboxStatus, int>> counts(DataScope scope);

  /// Returns the highest [StoredEntry.sequence], or 0.
  Future<int> lastSequence(DataScope scope);

  /// Returns how far [feed] was read, or `null` if it never was.
  Future<StoredCheckpoint?> checkpoint(DataScope scope, String feed);

  /// Returns the records collected with [SyncWriter.stage].
  Future<List<StoredRecord>> staged(DataScope scope, String feed);

  /// Returns the ID that the server gave to a record, or `null`.
  Future<String?> assignedId(DataScope scope, RecordRef ref);
}

/// Changes a [DurableSyncStore].
abstract interface class SyncWriter implements SyncReader {
  /// Saves a record, replacing an earlier one.
  Future<void> putRecord(DataScope scope, StoredRecord record);

  /// Removes a record.
  Future<void> removeRecord(DataScope scope, RecordRef ref);

  /// Saves a write, replacing an earlier one with the same ID.
  Future<void> putEntry(DataScope scope, StoredEntry entry);

  /// Removes finished writes that last changed before [before] and no longer
  /// [StoredEntry.shows]. Writes that are open or [OutboxStatus.rejected] stay.
  Future<void> removeFinished(DataScope scope, DateTime before);

  /// Saves how far [feed] was read. `null` forgets it.
  Future<void> putCheckpoint(
    DataScope scope,
    String feed,
    StoredCheckpoint? checkpoint,
  );

  /// Collects a record of a new copy of [feed].
  ///
  /// It replaces one that was collected earlier, unless that has a higher
  /// revision: the answer to a repeated write can hold an old record.
  Future<void> stage(DataScope scope, String feed, StoredRecord record);

  /// Forgets the collected records of [feed].
  Future<void> clearStaged(DataScope scope, String feed);

  /// Remembers the ID that the server gave to a record.
  Future<void> putAssignedId(DataScope scope, RecordRef ref, String id);

  /// Removes everything of [scope].
  Future<void> clear(DataScope scope);
}
