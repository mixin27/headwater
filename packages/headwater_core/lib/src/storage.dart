import 'dart:async';

import 'package:meta/meta.dart';

import 'query_key.dart';
import 'request.dart';
import 'scope.dart';
import 'snapshot.dart';

/// Keeps copies of loaded values, so they survive a restart.
///
/// Everything in it can be loaded again, so a store may drop values at any
/// time. A client calls one method at a time and waits for it to finish, which
/// keeps writes and removals in order.
///
/// A method that throws does not fail a read: the client loads the value from
/// its source instead. Each change must be saved completely or not at all.
abstract interface class CacheStore {
  /// Returns the value for [key], or `null`. Values of other scopes must never
  /// be returned.
  Future<StoredValue?> read(DataScope scope, QueryKey key);

  /// Saves [value], replacing an earlier one.
  Future<void> write(DataScope scope, QueryKey key, StoredValue value);

  /// Marks the selected values as out of date.
  Future<void> invalidate(DataScope scope, StoreSelection selection);

  /// Removes the selected values.
  Future<void> remove(DataScope scope, StoreSelection selection);

  /// Removes every value of [scope].
  Future<void> clear(DataScope scope);

  /// Removes values of all scopes that expired before [now], and any beyond the
  /// store's own size limit.
  Future<void> prune(DateTime now);
}

/// A value in a [CacheStore].
@immutable
final class StoredValue {
  /// Creates a stored value.
  const StoredValue({
    required this.data,
    required this.schema,
    required this.version,
    required this.validatedAt,
    required this.expiresAt,
    this.info = const ResponseInfo(),
    this.tags = const {},
    this.invalidated = false,
  });

  /// The encoded value.
  final String data;

  /// The name of the format of [data].
  final String schema;

  /// The version of the format of [data].
  final int version;

  /// When the source last confirmed the value, in UTC.
  final DateTime validatedAt;

  /// When the value may no longer be used, in UTC.
  final DateTime expiresAt;

  /// What the server said about caching the value.
  final ResponseInfo info;

  /// The tags of the query.
  final Set<String> tags;

  /// Whether the value was marked as out of date.
  final bool invalidated;
}

/// Chooses values in a [CacheStore].
@immutable
sealed class StoreSelection {
  const StoreSelection();

  /// Whether a value with [key] and [tags] is chosen.
  bool matches(QueryKey key, Set<String> tags);
}

/// Chooses by key.
final class KeySelection extends StoreSelection {
  /// Chooses [key], or every key that starts with it if [exact] is `false`.
  const KeySelection(this.key, {this.exact = true});

  /// The key, or the start of the keys.
  final QueryKey key;

  /// Whether only [key] itself is chosen.
  final bool exact;

  @override
  bool matches(QueryKey key, Set<String> tags) =>
      exact ? key == this.key : key.startsWith(this.key);
}

/// Chooses values that have any of [tags].
final class TagSelection extends StoreSelection {
  /// Creates a selection.
  const TagSelection(this.tags);

  /// The tags to look for.
  final Set<String> tags;

  @override
  bool matches(QueryKey key, Set<String> tags) => tags.any(this.tags.contains);
}

/// Connects a query to records that the app keeps in its own database.
///
/// The records are the truth: a client shows what [read] returns, never a
/// loaded value that was not saved. It never deletes records.
abstract interface class RecordOwner<T> {
  /// Reads the value from the records, or [Absent] if there is none.
  Future<DataValue<T>> read(DataScope scope);

  /// Saves a value that was loaded from the source.
  ///
  /// The change must be visible to [read] when this completes. If it throws,
  /// nothing may be saved.
  Future<void> save(DataScope scope, T value);

  /// Reports that the records may have changed, whoever changed them.
  Stream<void> changes(DataScope scope);
}
