import 'package:meta/meta.dart';

import 'failure.dart';

/// A value that may be missing. It keeps "no data yet" apart from data that is
/// `null`.
@immutable
sealed class DataValue<T> {
  const DataValue();
}

/// There is no usable value.
final class Absent<T> extends DataValue<T> {
  /// Creates a missing value.
  const Absent();

  @override
  bool operator ==(Object other) => other is Absent<T>;

  @override
  int get hashCode => (Absent<T>).hashCode;

  @override
  String toString() => 'Absent';
}

/// There is a value, which can itself be `null`.
final class Present<T> extends DataValue<T> {
  /// Wraps [value].
  const Present(this.value);

  /// The loaded value.
  final T value;

  @override
  bool operator ==(Object other) => other is Present<T> && other.value == value;

  @override
  int get hashCode => Object.hash(Present<T>, value);

  /// Leaves the value out, because it can be private.
  @override
  String toString() => 'Present';
}

/// How current a snapshot's value is.
enum Freshness {
  /// There is no value.
  none,

  /// The value is within its stale time.
  fresh,

  /// The value is usable but due for a refresh.
  stale,
}

/// Whether a request is running.
enum FetchActivity {
  /// Nothing is running.
  idle,

  /// A request is running, waiting for its turn, or about to be retried, or the
  /// value is being read from disk.
  fetching,
}

/// Everything known about a query at one moment.
///
/// The value, its age, the running request and the last failure are separate.
/// A failed refresh therefore does not hide data that is still usable.
@immutable
final class DataSnapshot<T> {
  /// Creates a snapshot.
  const DataSnapshot({
    required this.value,
    required this.freshness,
    required this.activity,
    this.failure,
    this.validatedAt,
    this.revision = 0,
    this.pendingWrites = 0,
  });

  /// A snapshot with no value and nothing running.
  const DataSnapshot.empty({this.failure})
    : value = const Absent(),
      freshness = Freshness.none,
      activity = FetchActivity.idle,
      validatedAt = null,
      revision = 0,
      pendingWrites = 0;

  /// The value, or [Absent].
  final DataValue<T> value;

  /// How current [value] is.
  final Freshness freshness;

  /// Whether a request is running.
  final FetchActivity activity;

  /// Why the last request failed. A later success clears it.
  final DataFailure? failure;

  /// When the source last confirmed [value], in UTC. `null` if that is not
  /// known.
  final DateTime? validatedAt;

  /// Increases each time a client accepts a new value.
  final int revision;

  /// How many writes changed [value] here without an answer from the server
  /// yet, or with an uncertain one.
  final int pendingWrites;

  /// Whether there is a value, including a `null` one.
  bool get hasValue => value is Present<T>;

  /// The value, or `null` if there is none.
  T? get valueOrNull => switch (value) {
    Present(:final value) => value,
    Absent() => null,
  };

  /// Whether the first load is running.
  bool get isLoading => !hasValue && activity == FetchActivity.fetching;

  /// Whether a request is running while a value is already shown.
  bool get isRefreshing => hasValue && activity == FetchActivity.fetching;

  /// Whether the value is due for a refresh.
  bool get isStale => freshness == Freshness.stale;

  @override
  bool operator ==(Object other) =>
      other is DataSnapshot<T> &&
      other.value == value &&
      other.freshness == freshness &&
      other.activity == activity &&
      other.failure == failure &&
      other.validatedAt == validatedAt &&
      other.revision == revision &&
      other.pendingWrites == pendingWrites;

  @override
  int get hashCode => Object.hash(
    value,
    freshness,
    activity,
    failure,
    validatedAt,
    revision,
    pendingWrites,
  );

  /// Leaves the value out, because it can be private.
  @override
  String toString() =>
      'DataSnapshot($value, ${freshness.name}, ${activity.name}'
      '${failure == null ? '' : ', $failure'})';
}
