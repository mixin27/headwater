part of 'store.dart';

/// A change to one record. It is provisional or final depending on its use.
sealed class _EntityEdit<E> implements LocalEdit {
  const _EntityEdit(this.type);

  final EntityType<E> type;

  Object get id;

  DataValue<E> apply(DataValue<E> value);

  /// Makes the change for good. Returns whether the record was there.
  bool commit(_Scope scope, _Write write);

  _Record<E>? find(_Scope scope) => scope.find(type, id);

  /// Throws what the change would throw.
  void check(_Scope scope) {
    final record = find(scope);
    if (record != null) apply(record.view);
  }

  void begin(_Scope scope, String operationId) {
    final record = scope.table(type).open(id);
    (record.edits ??= EditStack()).add(operationId, apply);
    scope
      ..editing.add(record)
      ..answered.add(record)
      ..touch(record);
  }
}

final class _Put<E> extends _EntityEdit<E> {
  _Put(super.type, this.value);

  final E value;

  @override
  late final Object id = type.id(value);

  @override
  void check(_Scope scope) => type._check(value);

  @override
  DataValue<E> apply(DataValue<E> value) => Present(this.value);

  @override
  bool commit(_Scope scope, _Write write) {
    scope.take(type, value, write);
    return true;
  }
}

final class _Patch<E> extends _EntityEdit<E> {
  const _Patch(super.type, this.id, this.change);

  @override
  final Object id;

  final E Function(E value) change;

  @override
  DataValue<E> apply(DataValue<E> value) =>
      value is Present<E> ? Present(change(value.value)) : value;

  @override
  bool commit(_Scope scope, _Write write) =>
      scope.table(type).open(id).patch(apply, write);
}

final class _Remove<E> extends _EntityEdit<E> {
  const _Remove(super.type, this.id, this.revision);

  @override
  final Object id;

  final Comparable<dynamic>? revision;

  @override
  DataValue<E> apply(DataValue<E> value) => Absent<E>();

  @override
  bool commit(_Scope scope, _Write write) {
    scope.table(type).open(id).remove(revision, write);
    return true;
  }
}
