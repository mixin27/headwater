import 'dart:async';

import 'package:headwater_core/headwater_core.dart';

/// Loads a value from its source.
typedef Fetcher<T> = FutureOr<T> Function(QueryContext context);

/// What a [Fetcher] knows about the request it is serving.
final class QueryContext {
  /// Creates a context. Clients do this for you.
  const QueryContext({required this.scope, required this.cancelSignal});

  /// The scope the result will belong to. Use the credentials that match it.
  final DataScope scope;

  /// Triggers when nobody needs the result anymore.
  final CancelSignal cancelSignal;
}

/// How long a value stays fresh, usable and in memory.
final class QueryPolicy {
  /// Creates a policy.
  const QueryPolicy({
    this.staleTime = const Duration(seconds: 30),
    this.retentionTime = const Duration(minutes: 5),
    this.maxAge = const Duration(hours: 24),
  });

  /// How long a value is served without a refresh.
  final Duration staleTime;

  /// How long an unused value stays in memory.
  final Duration retentionTime;

  /// The age at which a value is no longer served, even if refreshing fails.
  final Duration maxAge;

  /// Throws a [ConfigurationFailure] if the durations contradict each other.
  void validate() {
    if (staleTime.isNegative || retentionTime.isNegative) {
      throw const ConfigurationFailure(
        'staleTime and retentionTime must not be negative.',
      );
    }
    if (maxAge <= Duration.zero) {
      throw const ConfigurationFailure('maxAge must be longer than zero.');
    }
    if (staleTime > maxAge) {
      throw const ConfigurationFailure(
        'staleTime must not be longer than maxAge.',
      );
    }
  }
}

/// Describes a value and how to load it.
///
/// Queries are cheap to create. Two queries with equal keys share one cached
/// value and one request, so they must have the same type `T`. When they
/// differ in [fetcher] or [policy], the one used last applies.
final class DataQuery<T> {
  /// Creates a query.
  const DataQuery({
    required this.key,
    required this.fetcher,
    this.policy,
    this.label,
  });

  /// Identifies the value.
  final QueryKey key;

  /// Loads the value.
  final Fetcher<T> fetcher;

  /// How long the value stays usable. `null` keeps the policy already in use
  /// for this key, or else the client's default.
  final QueryPolicy? policy;

  /// A name for diagnostic events. Use a constant without private data.
  final String? label;
}
