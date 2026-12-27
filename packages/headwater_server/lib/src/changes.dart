import 'json.dart';
import 'store.dart';
import 'types.dart';

/// The version of a record that a device knew.
typedef Base = ({String collection, String id, int? revision});

/// Reads and changes records in one transaction. A record that changes several
/// times gets one new revision.
base class RecordChanges<Db> {
  /// Used by `SyncServer`.
  RecordChanges(this._store, this._collections);

  final StoreWriter<Db> _store;
  final Set<String> _collections;
  final Map<(String, String), Json?> _changes = {};

  /// What the store uses for the transaction, such as a PostgreSQL session. Use
  /// it to change your own tables together with the records. Never commit or
  /// roll back with it.
  Db get db => _store.db;

  /// Returns a record with the changes made so far, or `null`. The result is a
  /// copy, so changing it has no effect without [put].
  Future<Json?> get(String collection, String id) async {
    _check(collection, id);
    final key = (collection, id);
    final value = _changes.containsKey(key)
        ? _changes[key]
        : (await _store.record(collection, id))?.value;
    return value == null ? null : copyJson(value);
  }

  /// Adds or replaces a record.
  void put(String collection, String id, Json value) {
    _check(collection, id);
    _changes[(collection, id)] = copyJson(value);
  }

  /// Removes a record, if it is there.
  void remove(String collection, String id) {
    _check(collection, id);
    _changes[(collection, id)] = null;
  }

  void _check(String collection, String id) {
    if (!_collections.contains(collection)) {
      throw ArgumentError.value(collection, 'collection', 'No feed has it');
    }
    if (!isRecordId(id)) {
      throw ArgumentError('The ID of a record is not valid.');
    }
  }
}

/// Saves the changes that the code of an app made.
Future<List<StoredRecord>> saveChanges<Db>(
  RecordChanges<Db> changes,
  WriteSource? source,
) async {
  final list = <RecordChange>[];
  for (final MapEntry(key: (collection, id), :value)
      in changes._changes.entries) {
    if (value == null &&
        (await changes._store.record(collection, id))?.value == null) {
      continue;
    }
    list.add((collection: collection, id: id, value: value));
  }
  return list.isEmpty ? const [] : changes._store.save(list, source);
}

/// A write from a device while it is applied.
final class DeviceWrite<S extends SyncSession, Db> extends RecordChanges<Db> {
  /// Used by `SyncServer`.
  DeviceWrite(
    super.store,
    super.collections, {
    required this.session,
    required this.id,
    required Set<(String collection, String id)> bases,
  }) : _bases = bases;

  /// Who sent it.
  final S session;

  /// The ID that the device gave it.
  final String id;

  /// The IDs that new records got so far.
  final List<AssignedId> ids = [];

  final Set<(String, String)> _bases;

  /// Refuses the whole write, and undoes what it did. The device shows [code],
  /// a fixed word such as `sold_out`, never text about a person.
  Never refuse(String code) => throw Refusal(code);

  /// Refuses the write if the device did not say which version of the record it
  /// knew. If it did, the version was compared before.
  void requireBase(String collection, String id) {
    if (!_bases.contains((collection, id))) refuse('invalid_write');
  }

  /// Tells the device that its new record [id] is now called [assigned].
  void assignId(String collection, String id, String assigned) {
    if (!isRecordId(assigned)) {
      throw ArgumentError('The assigned ID is not valid.');
    }
    ids.add((collection: collection, id: id, assigned: assigned));
  }
}
