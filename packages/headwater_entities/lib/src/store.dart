import 'dart:async';

import 'package:headwater_core/headwater_core.dart';

import 'shared_list.dart';

part 'edits.dart';
part 'record.dart';
part 'scope.dart';
part 'type.dart';

/// Keeps one version of every record for a client.
///
/// Create one for each client and pass it as `ClientConfig.entities`. Queries
/// with `entities` put their records here. A record stays while a query, a
/// listener or an unanswered write uses it.
final class EntityStore implements EntityHost, Inspectable {
  _Scope? _current;

  /// Scopes that were left without removing their values.
  final Map<DataScope, _Scope> _parked = {};

  _Scope get _open => _current ?? (throw const ClosedFailure());

  /// How many records are in memory, for every scope. For diagnostics.
  int get length => [
    ?_current,
    ..._parked.values,
  ].fold(0, (sum, scope) => sum + scope.length);

  @override
  Inspection inspect() => Inspection(
    'records',
    facts: {'inMemory': length},
    items: [
      for (final table in _current?._tables.values ?? const <_Table<Object?>>[])
        {
          'label': table.type.name,
          'records': table.records.length,
          'edited': table.records.values
              .where(_current!.editing.contains)
              .length,
        },
    ],
  );

  /// Returns a record, or `null` if it is not in memory or was removed.
  E? get<E>(EntityType<E> type, Object id) =>
      switch (_open.find(type, id)?.view) {
        Present(:final value) => value,
        _ => null,
      };

  /// Watches one record. Each listener first receives the current one.
  ///
  /// It gives `null` while the record is not loaded, and after it was removed.
  /// This does not load anything: a query does. The stream ends when the scope
  /// changes or the client closes.
  Stream<E?> watch<E>(EntityType<E> type, Object id) =>
      Stream.multi((controller) {
        final scope = _current;
        if (scope == null) {
          controller
            ..addError(const ClosedFailure(), StackTrace.current)
            ..close();
          return;
        }
        final record = scope.table(type).open(id);
        final watch = _Watch<E?>(
          scope,
          controller,
          () => switch (record.view) {
            Present(:final value) => value,
            _ => null,
          },
          null,
          (watch) => scope.run(() => record.release(watch)),
        );
        record.holders.add(watch);
        watch.start();
      });

  /// Returns the records in one group of [index], in no particular order.
  ///
  /// It only knows the records in memory, so do not present the result as
  /// everything there is.
  List<E> lookup<E, K extends Object>(EntityIndex<E, K> index, K key) =>
      _open.table(index.type).index(index).values(key);

  /// Watches one group of [index]. See [lookup].
  Stream<List<E>> watchIndex<E, K extends Object>(
    EntityIndex<E, K> index,
    K key,
  ) => Stream.multi((controller) {
    final scope = _current;
    if (scope == null) {
      controller
        ..addError(const ClosedFailure(), StackTrace.current)
        ..close();
      return;
    }
    final group = scope.table(index.type).index(index);
    final watch = _Watch<List<E>>(
      scope,
      controller,
      () => group.values(key),
      const [],
      (watch) => group.unwatch(key, watch),
    );
    group.watch(key, watch);
    watch.start();
  });

  /// Applies changes that the server made, such as a message about new data.
  ///
  /// They take effect together: every query and listener sees all of them or
  /// none. Older versions are ignored if the records have a revision.
  ///
  /// Pass the [operationId] of a write if this is its result. Its local edits
  /// on these records are then removed, so they do not count twice.
  ///
  /// Returns `false` if a patch was skipped because its record is not loaded.
  /// Records that nothing uses are not kept.
  bool commit(List<LocalEdit> changes, {String? operationId}) {
    final scope = _open;
    final edits = _read(changes);
    for (final edit in edits) {
      edit.check(scope);
    }
    return scope.run(() {
      final write = _Write.local(++scope.now);
      var complete = true;
      for (final edit in edits) {
        if (operationId != null) edit.find(scope)?.removeEdit(operationId);
        if (!edit.commit(scope, write)) complete = false;
      }
      return complete;
    });
  }

  static List<_EntityEdit<Object?>> _read(List<LocalEdit> edits) => [
    for (final edit in edits)
      edit is _EntityEdit<Object?>
          ? edit
          : throw const ConfigurationFailure(
              'Only edits made by an EntityType can be used here.',
            ),
  ];

  _Scope? _find(DataScope scope) =>
      _current?.scope == scope ? _current : _parked[scope];

  @override
  void open(DataScope scope) {
    if (_current != null) {
      throw const ConfigurationFailure(
        'Another client uses this EntityStore. Create one for each client.',
      );
    }
    _current = _Scope(scope);
  }

  @override
  EntityBinding<T> bind<T>(
    DataScope scope,
    EntityShape<T> shape,
    void Function({required bool reload}) onChanged,
  ) {
    if (shape is! _Shape<T>) {
      throw const ConfigurationFailure(
        'entities must come from an EntityType, such as products.list.',
      );
    }
    final found = _find(scope) ?? (throw const ClosedFailure());
    return _Binding<T>(found, shape, onChanged);
  }

  @override
  void begin(DataScope scope, String operationId, List<LocalEdit> edits) {
    final found = _find(scope) ?? (throw const ClosedFailure());
    final read = _read(edits);
    for (final edit in read) {
      edit.check(found);
    }
    found.run(() {
      for (final edit in read) {
        edit.begin(found, operationId);
      }
    });
  }

  @override
  void settle(
    DataScope scope,
    String operationId,
    EditResult result,
    List<LocalEdit> results,
  ) {
    final found = _find(scope);
    if (found == null) return;
    final accepted = _read(results);
    for (final edit in accepted) {
      edit.check(found);
    }
    found.settle(operationId, result, accepted);
  }

  @override
  void changeScope(DataScope scope, {required bool purge}) {
    final old = _open;
    if (scope == old.scope) {
      if (purge) _current = _Scope(scope);
    } else {
      _current = _parked.remove(scope) ?? _Scope(scope);
      if (!purge) _parked[old.scope] = old;
    }
    old.endWatches();
    if (purge) old.clear();
    _parked.removeWhere((_, parked) => parked.length == 0);
  }

  @override
  void close() {
    final scopes = [?_current, ..._parked.values];
    _current = null;
    _parked.clear();
    for (final scope in scopes) {
      scope
        ..endWatches()
        ..clear();
    }
  }
}
