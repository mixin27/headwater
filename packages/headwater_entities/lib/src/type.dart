part of 'store.dart';

/// Describes one kind of record.
///
/// All functions here must only depend on their arguments, and must not use the
/// client.
final class EntityType<E> {
  /// Describes records named [name]. Use each name for one type only.
  EntityType(
    this.name, {
    required this.id,
    this.revision,
    this.merge,
    this.parts = const [],
  });

  /// Identifies this kind of record.
  final String name;

  /// Returns the ID of a record. It must not change.
  final Object Function(E value) id;

  /// Returns the server's version of a record, such as a version number or the
  /// time of its last change. It must grow with every change.
  ///
  /// Without it, the order of requests decides which version is newer.
  final Comparable<dynamic>? Function(E value)? revision;

  /// Combines a newer record with the current one, for example to keep a field
  /// that lists leave out. By default the newer one replaces it.
  final E Function(E current, E newer)? merge;

  /// Other records inside this one. A kind of record cannot contain itself.
  final List<EntityPart<E>> parts;

  /// For a query whose value is one of these records.
  late final EntityShape<E> one = _OneShape<E>(this);

  /// For a query whose value is a list of these records.
  late final EntityShape<List<E>> list = _ListShape<E>(this);

  /// Replaces a whole record, or adds it.
  LocalEdit put(E value) => _Put<E>(this, value);

  /// Changes some of a record. It has no effect if the record is not loaded.
  ///
  /// Set fields to their final value instead of adding to them: other changes
  /// can arrive in between, and then [change] runs again on the new record.
  LocalEdit patch(Object id, E Function(E value) change) =>
      _Patch<E>(this, id, change);

  /// Removes a record, also from every list that contains it.
  ///
  /// With the server's [revision] of the removal, older versions of the record
  /// cannot bring it back.
  LocalEdit remove(Object id, {Comparable<dynamic>? revision}) =>
      _Remove<E>(this, id, revision);

  void _check(E value) {
    id(value);
    revision?.call(value);
    for (final part in parts) {
      part._check(value);
    }
  }
}

/// Records inside another record, such as the author of an article.
abstract base class EntityPart<E> {
  EntityPart._();

  /// Describes a part.
  ///
  /// [get] returns it, or `null` if there is none. [set] returns a copy of the
  /// record with a newer part.
  static EntityPart<E> of<E, P extends Object>(
    EntityShape<P> shape, {
    required P? Function(E whole) get,
    required E Function(E whole, P part) set,
  }) => _Part<E, P>(shape as _Shape<P>, get, set);

  void _check(E whole);

  /// Passes on the records in a loaded value.
  void _offer(_Scope scope, E whole, _Write write);

  /// Finds the records in a value that is now in use.
  _PartLayout<E>? _link(_Scope scope, E whole);
}

final class _Part<E, P extends Object> extends EntityPart<E> {
  _Part(this.shape, this.get, this.set) : super._();

  final _Shape<P> shape;
  final P? Function(E whole) get;
  final E Function(E whole, P part) set;

  @override
  void _check(E whole) {
    final part = get(whole);
    if (part != null) shape.check(part);
  }

  @override
  void _offer(_Scope scope, E whole, _Write write) {
    final part = get(whole);
    if (part != null) shape.split(scope, part, write);
  }

  @override
  _PartLayout<E>? _link(_Scope scope, E whole) {
    final part = get(whole);
    if (part == null) return null;
    return _PartLayoutOf(this, part, shape.split(scope, part, _Write.link()));
  }
}

abstract interface class _PartLayout<E> {
  Set<_Record<Object?>> get records;
  void changed(_Record<Object?> record);

  /// Puts the current version of the part into [whole].
  E weave(E whole, {required bool withEdits});
}

final class _PartLayoutOf<E, P extends Object> implements _PartLayout<E> {
  _PartLayoutOf(this.part, this.original, this.layout);

  final _Part<E, P> part;
  final P original;
  final _Layout<P> layout;

  @override
  Set<_Record<Object?>> get records => layout.records;

  @override
  void changed(_Record<Object?> record) => layout.changed(record);

  @override
  E weave(E whole, {required bool withEdits}) {
    // An edit that replaced the part itself knows better.
    if (!identical(part.get(whole), original)) return whole;
    final current = withEdits ? layout.build() : layout.buildAccepted();
    if (current is! Present<P> || identical(current.value, original)) {
      return whole;
    }
    try {
      return part.set(whole, current.value);
    } on Object {
      return whole;
    }
  }
}

/// Finds a group of records by something they have in common.
///
/// It covers the records in memory only, which can be fewer than the server
/// has.
final class EntityIndex<E, K extends Object> {
  /// Groups [type] by the result of [key]. Records with `null` are left out.
  const EntityIndex(this.type, this.key);

  /// The kind of record.
  final EntityType<E> type;

  /// Returns the group a record belongs to.
  final K? Function(E value) key;
}

/// A value that is made of records.
abstract base class _Shape<T> implements EntityShape<T> {
  /// Throws if a record cannot be read.
  void check(T value);

  /// Passes on the records in [value], and remembers how it is made of them.
  _Layout<T> split(_Scope scope, T value, _Write write);

  @override
  EntityShape<W> inside<W>(
    T Function(W whole) get,
    W Function(W whole, T part) set,
  ) => _InsideShape<W, T>(this, get, set);
}

abstract interface class _Layout<T> {
  Set<_Record<Object?>> get records;
  void changed(_Record<Object?> record);
  DataValue<T> build();
  DataValue<T> buildAccepted();
}

final class _OneShape<E> extends _Shape<E> {
  _OneShape(this.type);

  final EntityType<E> type;

  @override
  void check(E value) => type._check(value);

  @override
  _Layout<E> split(_Scope scope, E value, _Write write) =>
      _OneLayout(scope.take(type, value, write));
}

final class _OneLayout<E> implements _Layout<E> {
  _OneLayout(this.record);

  final _Record<E> record;

  @override
  late final Set<_Record<Object?>> records = {record};

  @override
  void changed(_Record<Object?> record) {}

  @override
  DataValue<E> build() => record.view;

  @override
  DataValue<E> buildAccepted() => record.accepted;
}

final class _ListShape<E> extends _Shape<List<E>> {
  _ListShape(this.type);

  final EntityType<E> type;

  @override
  void check(List<E> value) => value.forEach(type._check);

  @override
  _Layout<List<E>> split(_Scope scope, List<E> value, _Write write) =>
      _ListLayout([for (final item in value) scope.take(type, item, write)]);
}

final class _ListLayout<E> implements _Layout<List<E>> {
  _ListLayout(this.items);

  final List<_Record<E>> items;

  @override
  late final Set<_Record<Object?>> records = Set.identity()..addAll(items);

  SharedList<E>? _built;

  /// Where each record is in [_built]. `null` if a record is there twice.
  Map<_Record<Object?>, int>? _places;
  final Set<_Record<Object?>> _changed = Set.identity();

  @override
  void changed(_Record<Object?> record) => _changed.add(record);

  @override
  DataValue<List<E>> build() {
    final built = _built;
    if (built != null && _changed.isEmpty) return Present(built);
    final patched = built == null ? null : _patch(built);
    _changed.clear();
    return Present(_built = patched ?? _buildAll());
  }

  /// Replaces the changed records, or returns `null` if one came or went.
  SharedList<E>? _patch(SharedList<E> built) {
    final places = _places ??= _findPlaces();
    if (places == null) return null;
    final replaced = <int, E>{};
    for (final record in _changed) {
      final place = places[record];
      final value = (record as _Record<E>).view;
      if (place == null || value is! Present<E>) return null;
      replaced[place] = value.value;
    }
    return built.replace(replaced);
  }

  Map<_Record<Object?>, int>? _findPlaces() {
    if (records.length != items.length) return null;
    final places = Map<_Record<Object?>, int>.identity();
    for (final item in items) {
      // Records that changed since then are compared by the caller.
      if (_shown.contains(item)) places[item] = places.length;
    }
    return places;
  }

  Set<_Record<Object?>> _shown = const {};

  SharedList<E> _buildAll() {
    final shown = Set<_Record<Object?>>.identity();
    final values = <E>[];
    for (final item in items) {
      if (item.view case Present(:final value)) {
        shown.add(item);
        values.add(value);
      }
    }
    _shown = shown;
    _places = null;
    return SharedList(values);
  }

  @override
  DataValue<List<E>> buildAccepted() => Present(
    SharedList([
      for (final item in items)
        if (item.accepted case Present(:final value)) value,
    ]),
  );
}

final class _InsideShape<W, T> extends _Shape<W> {
  _InsideShape(this.shape, this.get, this.set);

  final _Shape<T> shape;
  final T Function(W whole) get;
  final W Function(W whole, T part) set;

  @override
  void check(W value) => shape.check(get(value));

  @override
  _Layout<W> split(_Scope scope, W value, _Write write) =>
      _InsideLayout(this, value, shape.split(scope, get(value), write));
}

final class _InsideLayout<W, T> implements _Layout<W> {
  _InsideLayout(this.shape, this.whole, this.layout);

  final _InsideShape<W, T> shape;
  final W whole;
  final _Layout<T> layout;

  @override
  Set<_Record<Object?>> get records => layout.records;

  @override
  void changed(_Record<Object?> record) => layout.changed(record);

  @override
  DataValue<W> build() => _fill(layout.build());

  @override
  DataValue<W> buildAccepted() => _fill(layout.buildAccepted());

  DataValue<W> _fill(DataValue<T> part) {
    if (part is! Present<T>) return Absent<W>();
    try {
      return Present(shape.set(whole, part.value));
    } on Object {
      return Present(whole);
    }
  }
}
