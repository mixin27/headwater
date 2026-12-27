part of 'engine.dart';

/// What to do if someone else changed a record that a write was based on.
enum OnConflict {
  /// Keeps the write and asks: see [SyncEngine.resolve].
  ask,

  /// Sends the write again, based on the newest data. It then overwrites the
  /// other change. If the record was removed, it asks.
  keepMine,

  /// Gives up the write.
  keepTheirs,

  /// Sends it again if the two changed different fields, and asks otherwise.
  /// Only for [RecordEdits]. Do not use it if fields depend on each other.
  mergeFields,
}

/// Describes a named action, such as a sale. It says what happened, and the
/// server works out the result from its current data.
///
/// ```dart
/// final sell = SyncOperation<Sale>(
///   name: 'sell',
///   toJson: (sale) => sale.toJson(),
///   fromJson: Sale.fromJson,
///   changes: (sale) => [
///     sales.put(sale),
///     for (final line in sale.lines)
///       products.patch(line.product, (p) => p.withStock(p.stock - line.count)),
///   ],
///   inOrder: false,
/// );
/// ```
///
/// Only the name and the input are saved, never the functions. So an app that
/// restarts, or a newer version of it, can go on with old writes.
final class SyncOperation<I> {
  /// Creates an operation.
  const SyncOperation({
    required this.name,
    required this.toJson,
    required this.fromJson,
    required this.changes,
    this.version = 1,
    this.upgrade,
    this.inOrder = true,
    this.checksRevision = false,
    this.onConflict = OnConflict.ask,
    this.withIds,
    this.invalidatesTags = const {},
  });

  /// Identifies the operation, on this device and for the server.
  final String name;

  /// The version of the input's format. Raise it when the format changes.
  final int version;

  /// Turns the input into something `jsonEncode` accepts.
  final Object? Function(I input) toJson;

  /// Reads the result of `jsonDecode`.
  final I Function(Map<String, Object?> json) fromJson;

  /// Turns an input saved with the older version `from` into the current form.
  /// Without it, such a write waits until the app can read it.
  final Map<String, Object?> Function(Map<String, Object?> json, int from)?
  upgrade;

  /// What to show until the server answers. It must depend only on the input.
  final List<RecordChange> Function(I input) changes;

  /// Whether the write waits for earlier writes to the same records.
  ///
  /// Use `false` for changes that give the same result in any order, such as
  /// adding to and taking from stock. One that is stuck then does not hold up
  /// the others. They still wait for writes to a record that the server does not
  /// have yet.
  final bool inOrder;

  /// Whether the server compares [OutboxEntry.revisionOf] with its own data and
  /// reports a conflict if they differ. Leave it out for actions that work with
  /// any data.
  final bool checksRevision;

  /// What to do with a conflict.
  final OnConflict onConflict;

  /// Replaces record IDs in the input. Needed if the server assigns IDs, see
  /// [SendAccepted.ids]. The function returns the assigned ID, or the ID itself
  /// if there is none.
  final I Function(I input, RecordIds ids)? withIds;

  /// Queries with these tags are out of date after the write.
  final Set<String> invalidatesTags;

  /// Pairs the operation with its input, for [SyncEngine.addGroup].
  SyncCall<I> call(I input) => SyncCall._(this, input);

  Map<String, Object?> _encode(I input) =>
      jsonDecode(jsonEncode(toJson(input))) as Map<String, Object?>;

  I _decode(Map<String, Object?> json, int from) {
    if (from == version) return fromJson(json);
    final upgrade = this.upgrade;
    if (upgrade == null || from > version) {
      throw const FormatException('The saved version is not supported.');
    }
    return fromJson(upgrade(json, from));
  }

  bool get _hasIds => withIds != null;

  SyncCall<I> _again(Map<String, Object?> json, int from) =>
      call(_decode(json, from));

  List<RecordChange> _changes(Map<String, Object?> json, int from) =>
      changes(_decode(json, from));

  /// Returns the input with assigned IDs, or `null` if it cannot be changed.
  Map<String, Object?>? _assignIds(
    Map<String, Object?> json,
    int from,
    RecordIds ids,
  ) {
    final withIds = this.withIds;
    return withIds == null ? null : _encode(withIds(_decode(json, from), ids));
  }
}

/// Finds the ID that the server gave to a record.
typedef RecordIds = String Function(String collection, String id);

/// An operation with its input.
final class SyncCall<I> {
  const SyncCall._(this.operation, this.input);

  /// What to do.
  final SyncOperation<I> operation;

  /// With what.
  final I input;

  _SavedCall _save() =>
      _SavedCall(operation.name, operation.version, operation._encode(input));
}

/// Changes to the fields of one record.
///
/// The server receives the ID as `id`, the changed fields as `fields`, and what
/// kind of edit it is as `kind`: `create`, `change` or `remove`.
final class RecordEdit {
  const RecordEdit._(this.kind, this.id, this.fields);

  factory RecordEdit._fromJson(Map<String, Object?> json) => RecordEdit._(
    RecordEditKind.values.byName(json['kind']! as String),
    json['id']! as String,
    json['fields']! as Map<String, Object?>,
  );

  /// What kind of edit this is.
  final RecordEditKind kind;

  /// The record's ID.
  final String id;

  /// The new values. A field that is gone is `null`.
  final Map<String, Object?> fields;

  /// The fields of a new record also hold its ID, under a name that only the
  /// collection knows.
  RecordEdit _withId(String newId) => RecordEdit._(kind, newId, {
    for (final MapEntry(:key, :value) in fields.entries)
      key: kind == RecordEditKind.create && value == id ? newId : value,
  });

  Object? _toJson() => {'kind': kind.name, 'id': id, 'fields': fields};
}

/// What a [RecordEdit] does.
enum RecordEditKind {
  /// Adds a record.
  create,

  /// Changes some fields.
  change,

  /// Removes the record.
  remove,
}

/// The edits of a [collection]: adding, changing and removing records.
///
/// The server must compare revisions, so that nobody overwrites a change they
/// have not seen. Use a [SyncOperation] for amounts that several devices change,
/// such as stock.
final class RecordEdits<T> {
  /// Creates the edits. [name] identifies them for the server.
  RecordEdits(
    this.collection, {
    String? name,
    OnConflict onConflict = OnConflict.ask,
    Set<String> invalidatesTags = const {},
  }) : operation = SyncOperation<RecordEdit>(
         name: name ?? '${collection.name}.edit',
         toJson: (edit) => edit._toJson(),
         fromJson: RecordEdit._fromJson,
         checksRevision: true,
         onConflict: onConflict,
         invalidatesTags: invalidatesTags,
         withIds: (edit, ids) => edit._withId(ids(collection.name, edit.id)),
         changes: (edit) => [
           switch (edit.kind) {
             RecordEditKind.create => collection.put(
               collection.fromJson(edit.fields),
             ),
             RecordEditKind.remove => collection.remove(edit.id),
             RecordEditKind.change => collection.patch(
               edit.id,
               (value) => collection.fromJson({
                 ..._fieldsOf(collection, value),
                 ...edit.fields,
               }),
             ),
           },
         ],
       );

  /// What is edited.
  final SyncCollection<T> collection;

  /// The operation behind the edits. Give it to the [SyncEngine].
  final SyncOperation<RecordEdit> operation;

  /// Adds [value].
  SyncCall<RecordEdit> create(T value) => operation.call(
    RecordEdit._(
      RecordEditKind.create,
      collection.id(value),
      _fieldsOf(collection, value),
    ),
  );

  /// Changes what differs between [before] and [after].
  SyncCall<RecordEdit> change(T before, T after) {
    final id = collection.id(before);
    if (collection.id(after) != id) {
      throw const ConfigurationFailure('An edit cannot change the ID.');
    }
    final old = _fieldsOf(collection, before);
    final fields = _fieldsOf(collection, after);
    return operation.call(
      RecordEdit._(RecordEditKind.change, id, {
        for (final name in {...old.keys, ...fields.keys})
          if (!_sameJson(old[name], fields[name])) name: fields[name],
      }),
    );
  }

  /// Removes the record [id].
  SyncCall<RecordEdit> remove(String id) =>
      operation.call(RecordEdit._(RecordEditKind.remove, id, const {}));

  static Map<String, Object?> _fieldsOf<T>(
    SyncCollection<T> collection,
    T value,
  ) => jsonDecode(collection._encode(value)) as Map<String, Object?>;
}

/// Whether two results of `jsonDecode` are equal. The order of keys does not
/// matter.
bool _sameJson(Object? a, Object? b) {
  if (a is Map<String, Object?> && b is Map<String, Object?>) {
    return a.length == b.length &&
        a.keys.every((key) => b.containsKey(key) && _sameJson(a[key], b[key]));
  }
  if (a is List<Object?> && b is List<Object?>) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_sameJson(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
