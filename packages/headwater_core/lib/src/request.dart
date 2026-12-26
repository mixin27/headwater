import 'dart:async';

import 'package:meta/meta.dart';

import 'cancellation.dart';
import 'scope.dart';

/// Loads a value from its source.
typedef Fetcher<T> = FutureOr<T> Function(QueryContext context);

/// Loads a value along with what the server said about caching it.
typedef ResultFetcher<T> =
    FutureOr<FetchResult<T>> Function(QueryContext context);

/// What a fetcher knows about the request it is serving.
final class QueryContext {
  /// Creates a context. Clients do this for you.
  const QueryContext({
    required this.scope,
    required this.cancelSignal,
    this.operationId = '',
    this.attempt = 1,
    this.timeLeft,
    this.validators,
  });

  /// The scope the result will belong to. Use the credentials that match it.
  final DataScope scope;

  /// Triggers when nobody needs the result anymore, or when time runs out.
  final CancelSignal cancelSignal;

  /// A random ID for this request, the same for each attempt. Send it to your
  /// server to match up logs.
  final String operationId;

  /// Which try this is, starting at 1.
  final int attempt;

  /// How much time was left when this try started.
  final Duration? timeLeft;

  /// Identifies the cached value, if there is one the server can confirm.
  final Validators? validators;
}

/// What a write knows about the request it is making.
final class MutationContext {
  /// Creates a context. Clients do this for you.
  const MutationContext({
    required this.scope,
    required this.cancelSignal,
    required this.operationId,
    this.attempt = 1,
  });

  /// The scope the write belongs to. Use the credentials that match it.
  final DataScope scope;

  /// Triggers when time runs out.
  final CancelSignal cancelSignal;

  /// Identifies this write. It stays the same for each attempt, so a server
  /// can use it to ignore repeats.
  final String operationId;

  /// Which try this is, starting at 1.
  final int attempt;
}

/// Lets a server confirm that a cached value has not changed.
@immutable
final class Validators {
  /// Creates validators.
  const Validators({this.etag, this.lastModified});

  /// The `ETag` response header, unchanged.
  final String? etag;

  /// The `Last-Modified` response header, unchanged.
  final String? lastModified;

  /// Whether there is nothing to send.
  bool get isEmpty => etag == null && lastModified == null;
}

/// What a server said about caching a response.
@immutable
final class ResponseInfo {
  /// Creates response information. The defaults add no limits.
  const ResponseInfo({
    this.validators,
    this.freshFor,
    this.mustRevalidate = false,
    this.storable = true,
  });

  /// Identifies this version of the value.
  final Validators? validators;

  /// How long the server allows the value to count as fresh. It can shorten a
  /// policy's stale time but never extend it.
  final Duration? freshFor;

  /// Whether a stale value must be confirmed before it is returned.
  final bool mustRevalidate;

  /// Whether the value may be kept once nobody is using it.
  final bool storable;
}

/// The outcome of a [ResultFetcher].
@immutable
sealed class FetchResult<T> {
  const FetchResult();
}

/// The server sent a value.
final class Fetched<T> extends FetchResult<T> {
  /// Wraps [value].
  const Fetched(this.value, {this.info = const ResponseInfo()});

  /// The loaded value.
  final T value;

  /// What the server said about caching it.
  final ResponseInfo info;
}

/// The server confirmed the cached value, for example with HTTP 304.
///
/// Return this only if [QueryContext.validators] was set.
final class NotModified<T> extends FetchResult<T> {
  /// Creates a confirmation. Without [info], what the server said earlier still
  /// applies.
  const NotModified({this.info});

  /// What the server said about caching the confirmed value.
  final ResponseInfo? info;
}
