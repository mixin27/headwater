import 'json.dart';

/// A record as the server has it.
final class StoredRecord {
  /// Creates a record.
  const StoredRecord({
    required this.collection,
    required this.id,
    required this.revision,
    required this.value,
  });

  /// Reads what [toJson] wrote.
  StoredRecord.fromJson(Json json)
    : collection = json['collection']! as String,
      id = json['id']! as String,
      revision = json['revision']! as int,
      value = json['value'] as Json?;

  /// The collection that it belongs to.
  final String collection;

  /// Its ID in the collection.
  final String id;

  /// Rises by one with each change.
  final int revision;

  /// The data, or `null` if the record was removed.
  final Json? value;

  /// The form in which it is saved in a receipt.
  Json toJson() => {
    'collection': collection,
    'id': id,
    'revision': revision,
    'value': value,
  };
}

/// A record that changed since a cursor.
final class ChangedRecord {
  /// Creates a changed record.
  const ChangedRecord(this.record, this.writes);

  /// The record as it is now.
  final StoredRecord record;

  /// The IDs of the asking user's writes that changed it.
  final List<String> writes;
}

/// What became of a write.
enum ReceiptStatus {
  /// It was done.
  applied,

  /// It was refused, and had no effect.
  rejected,

  /// A record was not as the device knew it, and there was no effect.
  conflict,
}

/// The ID that the server gave to a new record.
typedef AssignedId = ({String collection, String id, String assigned});

/// The final result of a write.
final class Receipt {
  /// The write was done.
  const Receipt.applied(this.records, {this.ids = const []})
    : status = ReceiptStatus.applied,
      code = null;

  /// The write was refused because of [code].
  const Receipt.rejected(String this.code)
    : status = ReceiptStatus.rejected,
      records = const [],
      ids = const [];

  /// The [records] are not as the device knew them.
  const Receipt.conflict(this.records)
    : status = ReceiptStatus.conflict,
      code = null,
      ids = const [];

  /// Reads what [toJson] wrote.
  Receipt.fromJson(Json json)
    : status = ReceiptStatus.values.byName(json['status']! as String),
      code = json['code'] as String?,
      records = [
        for (final record in json['records'] as List<Object?>? ?? const [])
          StoredRecord.fromJson(record! as Json),
      ],
      ids = [
        for (final id in json['ids'] as List<Object?>? ?? const [])
          (
            collection: (id! as Json)['collection']! as String,
            id: (id as Json)['id']! as String,
            assigned: id['assigned']! as String,
          ),
      ];

  /// What became of it.
  final ReceiptStatus status;

  /// Why it was refused.
  final String? code;

  /// The records that it changed, or that are in conflict.
  final List<StoredRecord> records;

  /// The IDs that new records got.
  final List<AssignedId> ids;

  /// The form in which it is saved.
  Json toJson() => {
    'status': status.name,
    'code': ?code,
    if (status != ReceiptStatus.rejected)
      'records': [for (final record in records) record.toJson()],
    if (ids.isNotEmpty) 'ids': idsToJson(),
  };

  /// The [ids] as JSON.
  List<Json> idsToJson() => [
    for (final (:collection, :id, :assigned) in ids)
      {'collection': collection, 'id': id, 'assigned': assigned},
  ];
}

/// A receipt, and what identifies the write that it belongs to.
typedef SavedReceipt = ({String digest, Receipt receipt});

/// Where a partition is in its list of changes.
///
/// `epoch` identifies the numbering, and cursors of another one are not valid.
/// `position` is the number of the last change. Changes up to `oldest` are no
/// longer listed.
typedef PartitionState = ({String epoch, int position, int oldest});

/// Records that changed, and up to where.
typedef ChangePage = ({
  List<ChangedRecord> records,
  int position,
  bool hasMore,
});

/// A change to save. A `value` of `null` removes the record.
typedef RecordChange = ({String collection, String id, Json? value});

/// The write that a change comes from.
typedef WriteSource = ({String principal, String write});

/// Reads one partition as it is at one moment.
abstract interface class StoreReader {
  /// Where the partition is now.
  Future<PartitionState> state();

  /// Existing records after [after], in the order of collection and ID.
  Future<List<StoredRecord>> existing(
    List<String> collections,
    ({String collection, String id})? after,
    int limit,
  );

  /// The current state of the records that changed after [position]. It never
  /// divides a write, so it can return more than [limit].
  ///
  /// [ChangedRecord.writes] are all writes of [principal] to the record after
  /// [position], also those that are beyond this page, because the data already
  /// has them.
  Future<ChangePage> changes(
    List<String> collections,
    int position,
    int limit,
    String principal,
  );
}

/// Changes one partition. Nobody else can change it meanwhile.
abstract interface class StoreWriter<Db> {
  /// What the store uses for the transaction.
  Db get db;

  /// The receipt of a write, or `null`.
  Future<SavedReceipt?> receipt(String principal, String id);

  /// Saves the receipt of a write.
  Future<void> saveReceipt(String principal, String id, SavedReceipt receipt);

  /// A record, also if it was removed.
  Future<StoredRecord?> record(String collection, String id);

  /// Runs [work]. If it throws, what it did to the database is undone.
  Future<T> attempt<T>(Future<T> Function() work);

  /// Saves changes as one entry of the list, and returns the new records.
  Future<List<StoredRecord>> save(
    List<RecordChange> changes,
    WriteSource? source,
  );
}

/// Saves records, changes and receipts.
abstract interface class SyncStore<Db> {
  /// Reads a partition as it is at one moment.
  Future<T> read<T>(
    String partition,
    Future<T> Function(StoreReader reader) work,
  );

  /// Runs [work] in a transaction. Changes of one partition must become visible
  /// in the order of their positions. If it is not known whether the transaction
  /// was saved, it throws an [UnknownOutcome].
  Future<T> write<T>(
    String partition,
    Future<T> Function(StoreWriter<Db> writer) work,
  );

  /// Calls [onChange] after changes by any server that uses the same database.
  /// `null` means that anything may have changed. Returns a function that stops.
  Future<Future<void> Function()> listen(
    void Function(String? partition, Set<String>? collections) onChange,
  );

  /// Drops old changes, removed records and receipts.
  Future<void> prune({required DateTime changes, required DateTime receipts});

  /// Makes all devices read everything again, and raises all revisions so that
  /// nobody keeps data from the time after the backup.
  Future<void> resetAfterRestore();
}

/// It is not known whether a transaction was saved.
final class UnknownOutcome implements Exception {
  /// Creates the exception. [cause] is the error of the store.
  const UnknownOutcome(this.cause);

  /// The error of the store.
  final Object cause;

  @override
  String toString() =>
      'UnknownOutcome: It is not known whether the transaction was saved. '
      '$cause';
}

/// How far [SyncStore.resetAfterRestore] raises revisions.
const revisionStep = 1000000;
