/// Why an operation did not produce a value.
///
/// Messages never include keys, scopes, response bodies or the text of the
/// original error, so a failure is safe to log.
sealed class DataFailure implements Exception {
  const DataFailure();

  /// A short, safe description.
  String get message;

  /// A fixed word for diagnostics, such as `timeout`. It never holds text from a
  /// server or an exception.
  String get reason => switch (this) {
    TransportFailure(:final problem) => problem.name,
    AccessFailure(:final problem) => problem.name,
    RejectedFailure() => 'rejected',
    DataFormatFailure() => 'format',
    FetchFailure() => 'exception',
    CacheMissFailure() => 'cacheMiss',
    StorageFailure() => 'storage',
    CapacityFailure() => 'capacity',
    ConfigurationFailure() => 'configuration',
    CancelledFailure() => 'cancelled',
    ScopeChangedFailure() => 'scopeChanged',
    ClosedFailure() => 'closed',
  };

  @override
  String toString() => '$runtimeType: $message';
}

/// A failure that came from the data source.
///
/// Throw one of these from a fetcher to say precisely what went wrong. Anything
/// else a fetcher throws becomes a [FetchFailure].
sealed class SourceFailure extends DataFailure {
  const SourceFailure();

  /// Whether trying the same request again could help.
  bool get canRetry;

  /// Whether the server may have acted on the request. For a write, `true`
  /// means that sending it again could repeat its effect.
  bool get mayHaveBeenApplied;
}

/// What went wrong between the app and the server.
enum TransportProblem {
  /// No connection was made, so the request was never sent.
  offline,

  /// The answer took too long.
  timeout,

  /// The connection broke, and it is not known how far the request got.
  interrupted,

  /// The server refused the request for now because there were too many.
  rateLimited,

  /// The server failed.
  server,
}

/// The server could not be reached or could not answer.
final class TransportFailure extends SourceFailure {
  /// Creates a transport failure.
  const TransportFailure(
    this.problem, {
    this.statusCode,
    this.retryAfter,
    this.cause,
  });

  /// What went wrong.
  final TransportProblem problem;

  /// The HTTP status, if there was a response.
  final int? statusCode;

  /// How long the server asked to wait before trying again.
  final Duration? retryAfter;

  /// The original error. It can hold private data, so check it before logging.
  final Object? cause;

  /// A server error is worth retrying unless its status says otherwise: 502,
  /// 503 and 504 are temporary, while 500 usually repeats.
  @override
  bool get canRetry =>
      problem != TransportProblem.server ||
      statusCode == null ||
      const {502, 503, 504}.contains(statusCode);

  @override
  bool get mayHaveBeenApplied => switch (problem) {
    TransportProblem.offline || TransportProblem.rateLimited => false,
    TransportProblem.timeout ||
    TransportProblem.interrupted ||
    TransportProblem.server => true,
  };

  @override
  String get message => switch (problem) {
    TransportProblem.offline => 'There is no connection.',
    TransportProblem.timeout => 'The request took too long.',
    TransportProblem.interrupted => 'The connection was interrupted.',
    TransportProblem.rateLimited => 'The server received too many requests.',
    TransportProblem.server =>
      'The server failed${statusCode == null ? '' : ' with $statusCode'}.',
  };
}

/// Why access was denied.
enum AccessProblem {
  /// The user is not signed in, or the session ended.
  unauthenticated,

  /// The user is not allowed to do this.
  forbidden,
}

/// The server denied access.
final class AccessFailure extends SourceFailure {
  /// Creates an access failure.
  const AccessFailure(this.problem);

  /// Why access was denied.
  final AccessProblem problem;

  @override
  bool get canRetry => false;

  @override
  bool get mayHaveBeenApplied => false;

  @override
  String get message => switch (problem) {
    AccessProblem.unauthenticated => 'The server requires signing in.',
    AccessProblem.forbidden => 'The server does not allow this.',
  };
}

/// The server understood the request and refused it, for example because a
/// field is invalid, the item does not exist or it was changed by someone else.
final class RejectedFailure extends SourceFailure {
  /// Creates a rejection.
  const RejectedFailure({this.statusCode, this.code, this.details});

  /// The HTTP status, if there was a response.
  final int? statusCode;

  /// The server's error code. Use a fixed code, not text about the user.
  final String? code;

  /// More from the server, such as field errors. It can hold private data, so
  /// check it before logging.
  final Object? details;

  @override
  bool get canRetry => false;

  @override
  bool get mayHaveBeenApplied => false;

  @override
  String get message =>
      'The server rejected the request'
      '${statusCode == null ? '' : ' with $statusCode'}.';
}

/// The server answered, but the answer could not be read.
final class DataFormatFailure extends SourceFailure {
  /// Creates a format failure.
  const DataFormatFailure({this.cause});

  /// The original error. It can hold private data, so check it before logging.
  final Object? cause;

  @override
  bool get canRetry => false;

  @override
  bool get mayHaveBeenApplied => true;

  @override
  String get message => 'The response could not be read.';
}

/// A fetcher or a write threw an error headwater does not know.
final class FetchFailure extends SourceFailure {
  /// Wraps the error that was thrown.
  const FetchFailure(this.cause, this.causeStackTrace);

  /// The original error. It can hold private data, so check it before logging.
  final Object cause;

  /// Where [cause] was thrown.
  final StackTrace causeStackTrace;

  @override
  bool get canRetry => false;

  @override
  bool get mayHaveBeenApplied => true;

  @override
  String get message => 'The request threw ${cause.runtimeType}.';
}

/// Nothing usable is cached, and the read was not allowed to use the network.
final class CacheMissFailure extends DataFailure {
  /// Creates a cache miss.
  const CacheMissFailure();

  @override
  String get message => 'There is no usable cached value.';
}

/// Data on this device could not be read, saved or removed.
final class StorageFailure extends DataFailure {
  /// Creates a storage failure.
  const StorageFailure({this.cause});

  /// The original error. It can hold private data, so check it before logging.
  final Object? cause;

  @override
  String get message => 'Data on this device could not be read or saved.';
}

/// Too much work is already waiting.
final class CapacityFailure extends DataFailure {
  /// Creates a capacity failure.
  const CapacityFailure();

  @override
  String get message => 'Too many requests are waiting.';
}

/// The query or client was set up incorrectly. Retrying does not help.
final class ConfigurationFailure extends DataFailure {
  /// Creates a failure whose [message] says how to fix the setup.
  const ConfigurationFailure(this.message);

  @override
  final String message;
}

/// The caller cancelled its own read.
final class CancelledFailure extends DataFailure {
  /// Creates a cancellation failure.
  const CancelledFailure();

  @override
  String get message => 'The read was cancelled.';
}

/// The client moved to another scope before the operation finished.
final class ScopeChangedFailure extends DataFailure {
  /// Creates a scope change failure.
  const ScopeChangedFailure();

  @override
  String get message => 'The client changed scope before the read finished.';
}

/// The client is closed.
final class ClosedFailure extends DataFailure {
  /// Creates a closed-client failure.
  const ClosedFailure();

  @override
  String get message => 'The client is closed.';
}
