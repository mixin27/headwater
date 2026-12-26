import 'dart:async';

import 'package:headwater_core/headwater_core.dart';

/// A [CacheStore] in memory that can fail or hang.
///
/// Give the same store to a second client to test a restart.
final class MemoryCacheStore implements CacheStore {
  final Map<(DataScope, QueryKey), StoredValue> _values = {};

  /// The names of the calls so far, such as `read`.
  final List<String> calls = [];

  /// If set, every call throws this.
  Object? failure;

  /// If set, calls wait for it before doing anything.
  Completer<void>? gate;

  /// How many values are stored, for all scopes.
  int get length => _values.length;

  /// Returns a stored value without counting as a call.
  StoredValue? peek(DataScope scope, QueryKey key) => _values[(scope, key)];

  /// Replaces a stored value without counting as a call, for example with a
  /// damaged one.
  void put(DataScope scope, QueryKey key, StoredValue value) =>
      _values[(scope, key)] = value;

  Future<R> _call<R>(String name, R Function() action) async {
    calls.add(name);
    await gate?.future;
    final failure = this.failure;
    // Tests choose what is thrown.
    // ignore: only_throw_errors
    if (failure != null) throw failure;
    return action();
  }

  @override
  Future<StoredValue?> read(DataScope scope, QueryKey key) =>
      _call('read', () => _values[(scope, key)]);

  @override
  Future<void> write(DataScope scope, QueryKey key, StoredValue value) =>
      _call('write', () => _values[(scope, key)] = value);

  @override
  Future<void> invalidate(DataScope scope, StoreSelection selection) =>
      _call('invalidate', () {
        _values.updateAll((id, value) {
          if (id.$1 != scope || !selection.matches(id.$2, value.tags)) {
            return value;
          }
          return StoredValue(
            data: value.data,
            schema: value.schema,
            version: value.version,
            validatedAt: value.validatedAt,
            expiresAt: value.expiresAt,
            info: value.info,
            tags: value.tags,
            invalidated: true,
          );
        });
      });

  @override
  Future<void> remove(DataScope scope, StoreSelection selection) =>
      _call('remove', () {
        _values.removeWhere(
          (id, value) => id.$1 == scope && selection.matches(id.$2, value.tags),
        );
      });

  @override
  Future<void> clear(DataScope scope) =>
      _call('clear', () => _values.removeWhere((id, _) => id.$1 == scope));

  @override
  Future<void> prune(DateTime now) => _call(
    'prune',
    () => _values.removeWhere((_, value) => !value.expiresAt.isAfter(now)),
  );
}
