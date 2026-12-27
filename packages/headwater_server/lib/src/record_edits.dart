import 'dart:async';

import 'changes.dart';
import 'json.dart';
import 'operation.dart';
import 'types.dart';

/// What an edit does.
enum RecordEditKind {
  /// Adds a record.
  create,

  /// Changes fields of a record.
  change,

  /// Removes a record.
  remove,
}

/// An edit as `RecordEdits` of `headwater_sync` sends it. A field that is gone
/// is `null` in `fields`.
typedef RecordEdit = ({RecordEditKind kind, String id, Json fields});

/// Lets devices add, change and remove the records of a [collection]. An edit of
/// a record that changed since is reported as a conflict.
///
/// - [fields] are those that devices may set. Others are refused.
/// - [mayEdit] says whether this user may make this edit. Without it, every
///   session may.
/// - [check] gets the record as it would be saved, and the one before, which is
///   `null` for a new record. It returns what to save. Use `write.refuse` if it
///   is not valid.
/// - [assignId] returns the ID for a new record. Without it, the device's ID is
///   kept.
/// - [idField] is the field that holds the ID.
ServerOperation<S, Db, RecordEdit> recordEdits<S extends SyncSession, Db>({
  required String collection,
  required Set<String> fields,
  FutureOr<bool> Function(S session, RecordEdit edit)? mayEdit,
  FutureOr<Json> Function(Json value, Json? before, DeviceWrite<S, Db> write)?
  check,
  String Function(String id)? assignId,
  String idField = 'id',
}) => ServerOperation(
  mayRun: mayEdit,
  parse: (input, _) {
    final {'kind': kind, 'id': id, 'fields': changed} = input;
    if (!isRecordId(id) ||
        changed is! Json ||
        !changed.keys.every(
          (name) => name == idField || fields.contains(name),
        ) ||
        changed.containsKey(idField) && changed[idField] != id) {
      throw Refusal('invalid_input');
    }
    return (
      kind: RecordEditKind.values.byName(kind! as String),
      id: id! as String,
      fields: changed,
    );
  },
  run: (edit, write) async {
    write.requireBase(collection, edit.id);
    if (edit.kind == RecordEditKind.remove) {
      return write.remove(collection, edit.id);
    }
    final before = await write.get(collection, edit.id);
    var id = edit.id;
    if (edit.kind == RecordEditKind.change) {
      if (before == null) write.refuse('not_found');
    } else if (assignId != null) {
      id = assignId(id);
      if (id != edit.id) write.assignId(collection, edit.id, id);
    }
    final value = {...?before, ...edit.fields, idField: id};
    write.put(
      collection,
      id,
      check == null ? value : await check(value, before, write),
    );
  },
);
