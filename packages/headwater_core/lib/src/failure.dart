/// Why an operation did not produce a value.
///
/// Messages never include keys, scopes, response bodies or the text of the
/// original error, so a failure is safe to log.
sealed class DataFailure implements Exception {
  const DataFailure();

  /// A short, safe description.
  String get message;

  @override
  String toString() => '$runtimeType: $message';
}

/// The fetcher threw an error.
final class FetchFailure extends DataFailure {
  /// Wraps the error a fetcher threw.
  const FetchFailure(this.cause, this.causeStackTrace);

  /// The original error. It can hold private data, so check it before logging.
  final Object cause;

  /// Where [cause] was thrown.
  final StackTrace causeStackTrace;

  @override
  String get message => 'The fetcher threw ${cause.runtimeType}.';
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
