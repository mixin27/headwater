part of 'store.dart';

/// The records of one kind.
final class _Table<E> {
  _Table(this.scope, this.type);

  final _Scope scope;
  final EntityType<E> type;
  final Map<Object, _Record<E>> records = {};
  final Map<EntityIndex<E, Object>, _Index<E, Object>> _indexes = {};

  /// Returns the record with [id], creating an unknown one if needed.
  _Record<E> open(Object id) => records.putIfAbsent(id, () {
    final record = _Record<E>(scope, this, id);
    scope.touch(record);
    return record;
  });

  _Index<E, K> index<K extends Object>(EntityIndex<E, K> index) =>
      _indexes.putIfAbsent(index, () {
            final created = _Index<E, K>(scope, index.key);
            records.values.forEach(created.place);
            return created;
          })
          as _Index<E, K>;

  void regroup(_Record<E> record) {
    for (final index in _indexes.values) {
      index.place(record);
    }
  }

  void ungroup(_Record<E> record) {
    for (final index in record.groups.keys.toList()) {
      index.leave(record);
    }
  }

  void remove(_Record<E> record) {
    records.remove(record.id);
    record.dispose();
  }
}

/// The groups of one [EntityIndex].
final class _Index<E, K extends Object> {
  _Index(this.scope, this.keyOf);

  final _Scope scope;
  final K? Function(E value) keyOf;
  final Map<K, Set<_Record<E>>> _groups = {};
  final Map<K, Set<_Watch<List<E>>>> _watches = {};

  List<E> values(K key) => [
    for (final record in _groups[key] ?? <_Record<E>>{})
      if (record.view case Present(:final value)) value,
  ];

  /// Moves a record that changed to the right group.
  void place(_Record<E> record) {
    K? next;
    if (record.view case Present(:final value)) {
      try {
        next = keyOf(value);
      } on Object {
        // Without a key it is in no group.
      }
    }
    if (record.groups[this] != next) leave(record);
    if (next == null) return;
    record.groups[this as _Index<E, Object>] = next;
    _groups.putIfAbsent(next, () => {}).add(record);
    _markWatches(next);
  }

  void leave(_Record<E> record) {
    final key = record.groups.remove(this) as K?;
    if (key == null) return;
    final group = _groups[key]!..remove(record);
    if (group.isEmpty) _groups.remove(key);
    _markWatches(key);
  }

  void _markWatches(K key) => _watches[key]?.forEach(scope.changedWatches.add);

  void watch(K key, _Watch<List<E>> watch) =>
      _watches.putIfAbsent(key, () => {}).add(watch);

  void unwatch(K key, _Watch<List<E>> watch) {
    final watches = _watches[key]?..remove(watch);
    if (watches != null && watches.isEmpty) _watches.remove(key);
  }
}

/// Everything known in one [DataScope].
final class _Scope {
  _Scope(this.scope);

  final DataScope scope;
  final Map<String, _Table<Object?>> _tables = {};
  final Set<_Binding<Object?>> bindings = {};
  final Set<_Watch<Object?>> watches = {};

  /// Records with edits.
  final Set<_Record<Object?>> editing = {};

  /// Records whose number of unanswered writes may have changed.
  final Set<_Record<Object?>> answered = {};

  /// Counts changes, to tell what happened before a request started.
  int now = 0;

  bool _isRunning = false;
  Set<_Record<Object?>> _touched = {};
  final Set<_Record<Object?>> _maybeUnused = {};
  final Set<_Binding<Object?>> changedBindings = {};
  final Set<_Watch<Object?>> changedWatches = {};

  int get length =>
      _tables.values.fold(0, (sum, table) => sum + table.records.length);

  _Table<E> table<E>(EntityType<E> type) {
    final found = _tables[type.name] ??= _Table<E>(this, type);
    if (found is _Table<E> && found.type.runtimeType == type.runtimeType) {
      return found;
    }
    throw ConfigurationFailure(
      'Two kinds of records are named "${type.name}". Use different names.',
    );
  }

  _Record<E>? find<E>(EntityType<E> type, Object id) => table(type).records[id];

  _Record<E> take<E>(EntityType<E> type, E value, _Write write) =>
      table(type).open(type.id(value))..offer(value, write);

  /// Whether a request is running that started before [time].
  bool hasLoadBefore(int time) => bindings.any((binding) {
    final start = binding.loadingSince;
    return start != null && start < time;
  });

  /// Notes that a record has to be looked at before the change ends.
  void touch(_Record<Object?> record) => _touched.add(record);

  /// Makes a change and then tells everyone once. [except] is not told.
  R run<R>(R Function() change, {_Binding<Object?>? except}) {
    if (_isRunning) return change();
    _isRunning = true;
    final R result;
    try {
      result = change();
    } finally {
      _isRunning = false;
      _refresh();
    }
    _tell(except);
    return result;
  }

  void _refresh() {
    // A record can only contain other kinds, so this ends.
    do {
      final round = _touched;
      _touched = {};
      for (final record in round) {
        _maybeUnused.add(record);
        if (!record.refresh()) continue;
        for (final holder in record.holders) {
          holder.recordChanged(record);
        }
      }
      if (_touched.isEmpty) _removeUnused();
    } while (_touched.isNotEmpty);
  }

  void _removeUnused() {
    for (final record in _maybeUnused.toList()) {
      if (record.isUnused) {
        _maybeUnused.remove(record);
        record.table.remove(record);
      } else if (record.holders.isNotEmpty) {
        // It is touched again when the last holder lets go.
        _maybeUnused.remove(record);
      }
    }
  }

  void _tell(_Binding<Object?>? except) {
    for (final binding in answered.isEmpty ? <_Binding<Object?>>{} : bindings) {
      if (answered.any(binding.contains)) changedBindings.add(binding);
    }
    answered.clear();
    final changed = changedBindings.toList();
    final watches = changedWatches.toList();
    changedBindings.clear();
    changedWatches.clear();
    for (final binding in changed) {
      if (!identical(binding, except)) binding.tell(reload: false);
    }
    for (final watch in watches) {
      watch.send();
    }
  }

  void settle(
    String operationId,
    EditResult result,
    List<_EntityEdit<Object?>> results,
  ) {
    final uncertain = <_Record<Object?>>[];
    run(() {
      final at = ++now;
      final known = Set<_Record<Object?>>.identity();
      for (final edit in results) {
        final record = edit.find(this);
        if (record != null) known.add(record);
      }
      for (final record in editing.toList()) {
        if (!(record.edits?.contains(operationId) ?? false)) continue;
        if (result == EditResult.rejected || known.contains(record)) {
          record.removeEdit(operationId);
          continue;
        }
        final confirmed = result == EditResult.confirmed;
        record.settleEdit(operationId, confirmed: confirmed, at: at);
        if (!confirmed) uncertain.add(record);
      }
      final write = _Write.local(at);
      for (final edit in results) {
        edit.commit(this, write);
      }
    });
    if (uncertain.isEmpty) return;
    for (final binding in bindings.toList()) {
      if (uncertain.any(binding.contains)) binding.tell(reload: true);
    }
  }

  void endWatches() {
    for (final watch in watches.toList()) {
      watch.end();
    }
  }

  /// Forgets everything. Bindings that are still open have no value anymore.
  void clear() {
    for (final binding in bindings.toList()) {
      binding.forget();
    }
    _tables.clear();
    editing.clear();
    answered.clear();
    _touched.clear();
    _maybeUnused.clear();
    changedBindings.clear();
    changedWatches.clear();
  }
}

final class _Binding<T> implements EntityBinding<T>, _Holder {
  _Binding(this.scope, this.shape, this.onChanged) {
    scope.bindings.add(this);
  }

  final _Scope scope;
  final _Shape<T> shape;
  final void Function({required bool reload}) onChanged;

  /// When the running request started.
  int? loadingSince;
  _Layout<T>? _layout;

  @override
  DataValue<T> get value => _value ??= _layout?.build() ?? Absent<T>();
  DataValue<T>? _value;

  @override
  DataValue<T> get accepted => _layout?.buildAccepted() ?? Absent<T>();

  @override
  Set<String> get pendingWrites => scope.editing.isEmpty
      ? const {}
      : {
          for (final record in scope.editing)
            if (contains(record)) ...?record.edits?.pending,
        };

  /// Whether [record] is in the value, or in a record in the value.
  bool contains(_Record<Object?> record) => record.holders.any(
    (holder) =>
        identical(holder, this) ||
        holder is _Record<Object?> && contains(holder),
  );

  @override
  void loadStarted() => loadingSince = ++scope.now;

  @override
  void loadEnded() {
    if (loadingSince == null) return;
    loadingSince = null;
    // Lets go of records that were kept for this request.
    scope.run(() {});
  }

  @override
  bool accept(T loaded) =>
      _accept(loaded, _Write.load(loadingSince ?? ++scope.now));

  @override
  bool restore(T saved, DateTime validatedAt) => _accept(
    saved,
    // Older than every request, and in the right order among saved values.
    _Write.load(validatedAt.millisecondsSinceEpoch - 100000000000000),
  );

  bool _accept(T loaded, _Write write) {
    shape.check(loaded);
    scope.run(() {
      _use(shape.split(scope, loaded, write));
    }, except: this);
    return write.isAmbiguous;
  }

  void _use(_Layout<T>? next) {
    final old = _layout;
    _layout = next;
    _value = null;
    final used = next?.records ?? const {};
    for (final record in used) {
      record.holders.add(this);
    }
    for (final record in old?.records ?? const <_Record<Object?>>{}) {
      if (!used.contains(record)) record.release(this);
    }
  }

  @override
  void recordChanged(_Record<Object?> record) {
    _layout?.changed(record);
    _value = null;
    scope.changedBindings.add(this);
  }

  void tell({required bool reload}) {
    if (scope.bindings.contains(this)) onChanged(reload: reload);
  }

  void forget() {
    _layout = null;
    _value = null;
    loadingSince = null;
  }

  @override
  void clear() => scope.run(() => _use(null), except: this);

  @override
  void close() {
    scope.bindings.remove(this);
    loadingSince = null;
    clear();
  }
}

/// One listener of a record or a group.
final class _Watch<T> implements _Holder {
  _Watch(this.scope, this.controller, this.read, this.empty, this.onEnd);

  final _Scope scope;
  final MultiStreamController<T> controller;
  final T Function() read;

  /// Replaces the last value when the scope ends.
  final T empty;
  final void Function(_Watch<T> watch) onEnd;

  /// Whether something changed while the listener was paused.
  bool _isBehind = false;

  void start() {
    scope.watches.add(this);
    controller
      ..onCancel = _stop
      ..onResume = () {
        if (_isBehind) send();
      };
    controller.add(read());
  }

  @override
  void recordChanged(_Record<Object?> record) => scope.changedWatches.add(this);

  void send() {
    if (!scope.watches.contains(this)) return;
    _isBehind = controller.isPaused;
    if (!_isBehind) controller.add(read());
  }

  void _stop() {
    if (scope.watches.remove(this)) onEnd(this);
  }

  void end() {
    _stop();
    controller
      ..add(empty)
      ..close();
  }
}
