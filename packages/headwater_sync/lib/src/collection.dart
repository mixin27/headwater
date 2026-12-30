part of 'engine.dart';

/// Describes one kind of synchronized record.
///
/// ```dart
/// final products = SyncCollection<Product>(
///   name: 'products',
///   id: (product) => product.id,
///   toJson: (product) => product.toJson(),
///   fromJson: Product.fromJson,
/// );
/// ```
final class SyncCollection<T> {
  /// Creates a collection.
  const SyncCollection({
    required this.name,
    required this.id,
    required this.toJson,
    required this.fromJson,
    this.project,
  });

  /// Names the collection, on this device and for the server.
  final String name;

  /// Returns the ID of a record.
  final String Function(T value) id;

  /// Turns a record into something `jsonEncode` accepts.
  final Object? Function(T value) toJson;

  /// Reads the result of `jsonDecode`. It must read what earlier versions of the
  /// app saved, and throw if the data does not fit.
  final T Function(Map<String, Object?> json) fromJson;

  /// Copies changed records to your app's own tables, for searching and joining.
  ///
  /// It runs in the same transaction as the change, so both are saved or none.
  /// `null` means that a record is gone. Use only the database in it, not the
  /// engine. It can run again after its changes were undone, because the
  /// database was in use.
  final Future<void> Function(DataScope scope, Map<String, T?> changes)?
  project;

  /// Refers to the record [id].
  RecordRef ref(String id) => RecordRef(name, id);

  /// Adds or replaces a record.
  RecordChange put(T value) => _TypedChange<T>(this, id(value), (_) => value);

  /// Changes a record, if it is there. [change] must return a new value and
  /// depend only on its argument, because it runs again on newer data.
  RecordChange patch(String id, T Function(T value) change) => _TypedChange<T>(
    this,
    id,
    (value) => value == null ? null : change(value as T),
  );

  /// Removes a record.
  RecordChange remove(String id) => _TypedChange<T>(this, id, (_) => null);

  T _decode(String json) => fromJson(jsonDecode(json) as Map<String, Object?>);

  String _encode(Object? value) => jsonEncode(toJson(value as T));

  /// Lays [changes] over the record. A change that no longer fits is skipped,
  /// unless it [mustFit].
  String? _replay(
    String? base,
    Iterable<RecordChange> changes, {
    bool mustFit = false,
  }) {
    if (changes.isEmpty) return base;
    Object? value = base == null ? null : _decode(base);
    for (final change in changes) {
      try {
        value = (change as _TypedChange<T>).change(value);
      } on Object {
        if (mustFit) rethrow;
      }
    }
    return value == null ? null : _encode(value);
  }

  Future<void> _project(DataScope scope, Map<String, String?> changes) async {
    await project?.call(scope, {
      for (final MapEntry(:key, :value) in changes.entries)
        key: value == null ? null : _decode(value),
    });
  }

  SyncRecord<T>? _view(StoredRecord? record) {
    final shown = record?.shown;
    if (record == null || shown == null) return null;
    return SyncRecord._(
      record.ref.id,
      _decode(shown),
      isPending: record.isPending,
      isAccepted: record.accepted != null,
      revision: record.revision,
    );
  }
}

/// How a write changes one record on this device. Get one from a
/// [SyncCollection].
sealed class RecordChange {
  const RecordChange();

  /// The record that changes.
  RecordRef get ref;
}

final class _TypedChange<T> extends RecordChange {
  _TypedChange(SyncCollection<T> collection, String id, this.change)
    : ref = collection.ref(id);

  @override
  final RecordRef ref;

  final Object? Function(Object? value) change;
}

/// A record as it should be shown.
final class SyncRecord<T> {
  const SyncRecord._(
    this.id,
    this.value, {
    required this.isPending,
    required this.isAccepted,
    required this.revision,
  });

  /// The record's ID.
  final String id;

  /// The record, with the writes that are not answered yet.
  final T value;

  /// Whether such writes affect [value].
  final bool isPending;

  /// Whether the server knows the record.
  final bool isAccepted;

  /// The server's revision that [value] is based on.
  final int? revision;
}

/// A record from the server.
final class RemoteRecord {
  /// Creates a record from its JSON [data].
  ///
  /// [revision] is a number that the server raises by one with each change of the
  /// record. Without it, the record that arrives last wins. [writes] are the IDs
  /// of the outbox entries that made the change, if the server knows them. A
  /// server that saves a write in parts needs [effectsOf] instead.
  const RemoteRecord(
    this.ref,
    Map<String, Object?> this.data, {
    this.revision,
    this.writes = const {},
    this.effectsOf = const {},
  });

  /// Says that a record was removed.
  const RemoteRecord.removed(
    this.ref, {
    this.revision,
    this.writes = const {},
    this.effectsOf = const {},
  }) : data = null;

  /// Which record this is.
  final RecordRef ref;

  /// The record, or `null` if it was removed.
  final Map<String, Object?>? data;

  /// The server's revision.
  final int? revision;

  /// The outbox entries whose effect became part of the record with this
  /// change.
  ///
  /// One such record proves that the server has all of the write. If its answer
  /// was lost, it is then not sent again.
  final Set<String> writes;

  /// Like [writes], but the server may not have the rest of the write yet.
  ///
  /// The record is not changed twice on screen, and the write is still sent
  /// until the server answers.
  final Set<String> effectsOf;
}
