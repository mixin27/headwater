part of 'store.dart';

/// Where new data comes from, which decides what it may replace.
final class _Write {
  /// Data that a request returned. [at] is when the request started.
  _Write.load(this.at) : isLoad = true, isLink = false;

  /// A change that is final as of [at].
  _Write.local(this.at) : isLoad = false, isLink = false;

  /// Data that is already in use, inside another record.
  _Write.link() : at = 0, isLoad = false, isLink = true;

  final int at;
  final bool isLoad;
  final bool isLink;

  /// Whether some of it may be older than what was kept instead.
  bool isAmbiguous = false;
}

/// Uses records, and wants to know when they change.
abstract interface class _Holder {
  void recordChanged(_Record<Object?> record);
}

/// One record in one scope.
final class _Record<E> implements _Holder {
  _Record(this.scope, this.table, this.id);

  static const _never = -1000000000000000;

  final _Scope scope;
  final _Table<E> table;
  final Object id;

  /// What the server accepted. [Absent] if it is unknown or was removed.
  DataValue<E> base = Absent<E>();

  /// Whether [base] is known. If it is known and absent, it was removed.
  bool isKnown = false;

  /// Whether [base] has changes that its revision does not cover.
  bool _isPatched = false;
  Comparable<dynamic>? _removedAt;

  /// When something other than a request last changed [base].
  int localAt = _never;

  /// When the request started that [base] is from.
  int _loadedAt = _never;

  EditStack<E>? edits;
  List<_PartLayout<E>> _parts = const [];

  /// [base] with edits, and with the current version of its parts.
  DataValue<E> view = Absent<E>();

  final Set<_Holder> holders = {};

  /// Its group in each index.
  final Map<_Index<E, Object>, Object> groups = Map.identity();

  EntityType<E> get type => table.type;

  DataValue<E> get accepted => _weave(base, withEdits: false);

  Comparable<dynamic>? get _revision => switch (base) {
    Present(:final value) => type.revision?.call(value),
    Absent() => _removedAt,
  };

  /// Takes [value] if it is newer than what is here.
  void offer(E value, _Write write) {
    if (write.isLink) {
      if (!isKnown) _setBase(value);
      return;
    }
    for (final part in type.parts) {
      part._offer(scope, value, write);
    }
    if (!_accepts(type.revision?.call(value), write)) return;
    final merge = type.merge;
    var next = value;
    if ((base, merge) case (Present(value: final current), final merge?)) {
      try {
        next = merge(current, value);
      } on Object {
        // Without a merge the newer record is still right.
      }
    }
    _setBase(next);
    _stamp(write);
    _isPatched = false;
  }

  bool _accepts(Comparable<dynamic>? incoming, _Write write) {
    if (!isKnown && !(write.isLoad && write.at < localAt)) return true;
    final current = _revision;
    final order = incoming == null || current == null
        ? null
        : incoming.compareTo(current);
    if (!write.isLoad) return order == null || order >= 0;
    if (write.at < localAt) {
      // Something changed the record while the request was running.
      if (order != null && !_isPatched) return order > 0;
      write.isAmbiguous = true;
      return !isKnown;
    }
    if (order == null) return write.at >= _loadedAt;
    return order > 0 || order == 0 && write.at >= _loadedAt;
  }

  void _stamp(_Write write) {
    if (write.isLoad) {
      _loadedAt = write.at;
      edits?.accept(write.at);
      if (edits != null) scope.answered.add(this);
      _fold();
    } else {
      localAt = write.at;
    }
  }

  void _setBase(E value) {
    final old = _parts;
    base = Present(value);
    isKnown = true;
    _removedAt = null;
    if (type.parts.isNotEmpty) {
      _parts = [for (final part in type.parts) ?part._link(scope, value)];
      _replaceHolder(old, _parts);
    }
    scope.touch(this);
  }

  void _replaceHolder(List<_PartLayout<E>> old, List<_PartLayout<E>> next) {
    final used = Set<_Record<Object?>>.identity();
    for (final part in next) {
      used.addAll(part.records);
    }
    for (final record in used) {
      record.holders.add(this);
    }
    for (final part in old) {
      for (final record in part.records) {
        if (!used.contains(record)) record.release(this);
      }
    }
  }

  /// Changes the record for good. Returns whether it is known.
  bool patch(DataValue<E> Function(DataValue<E> value) change, _Write write) {
    localAt = write.at;
    scope.touch(this);
    if (!isKnown) return false;
    _replaceBase(change(base));
    return true;
  }

  void remove(Comparable<dynamic>? revision, _Write write) {
    final current = _revision;
    if (revision != null &&
        current != null &&
        revision.compareTo(current) < 0) {
      return;
    }
    localAt = write.at;
    _clearBase();
    _removedAt = revision;
  }

  void _clearBase() {
    final old = _parts;
    _parts = const [];
    base = Absent<E>();
    isKnown = true;
    _isPatched = false;
    _replaceHolder(old, _parts);
    scope.touch(this);
  }

  /// Uses a changed version of [base].
  void _replaceBase(DataValue<E> next) {
    if (next is! Present<E>) {
      if (base is Present<E>) _clearBase();
      return;
    }
    final before = _revision;
    _setBase(next.value);
    final after = _revision;
    _isPatched = before == null || after == null || after == before;
  }

  /// Makes confirmed edits part of the record.
  void _fold() {
    final edits = this.edits;
    if (edits == null) return;
    final next = edits.fold(base);
    if (!identical(next, base)) _replaceBase(next);
    if (edits.isEmpty) this.edits = null;
    if (!(this.edits?.isEmpty ?? true)) return;
    scope.editing.remove(this);
  }

  void removeEdit(String operationId) {
    edits?.remove(operationId);
    scope
      ..answered.add(this)
      ..touch(this);
    _fold();
  }

  /// Ends the edits of a write without knowing the server's version.
  void settleEdit(
    String operationId, {
    required bool confirmed,
    required int at,
  }) {
    edits?.settle(operationId, confirmed: confirmed, at: at);
    // A request that is running may have read the record before the write.
    localAt = at;
    scope
      ..answered.add(this)
      ..touch(this);
    _fold();
  }

  @override
  void recordChanged(_Record<Object?> record) {
    for (final part in _parts) {
      if (part.records.contains(record)) part.changed(record);
    }
    scope.touch(this);
  }

  DataValue<E> _weave(DataValue<E> value, {required bool withEdits}) {
    if (value is! Present<E> || _parts.isEmpty) return value;
    final whole = _parts.fold(
      value.value,
      (whole, part) => part.weave(whole, withEdits: withEdits),
    );
    return identical(whole, value.value) ? value : Present(whole);
  }

  /// Computes [view] again. Returns whether it changed.
  bool refresh() {
    final next = _weave(edits?.apply(base) ?? base, withEdits: true);
    if (next == view) return false;
    view = next;
    table.regroup(this);
    return true;
  }

  void release(_Holder holder) {
    holders.remove(holder);
    scope.touch(this);
  }

  /// Whether nothing needs the record.
  ///
  /// One that changed while a request was running stays until that request ends,
  /// because its result may contain the old version.
  bool get isUnused =>
      holders.isEmpty &&
      !(edits?.isActive ?? false) &&
      !scope.hasLoadBefore(localAt);

  /// Lets go of its parts, because it is no longer in the table.
  void dispose() {
    _replaceHolder(_parts, const []);
    _parts = const [];
    table.ungroup(this);
    scope.editing.remove(this);
  }
}
