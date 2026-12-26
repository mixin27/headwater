import 'package:meta/meta.dart';

/// What happened inside a client.
enum DataEventKind {
  /// A read was answered from memory.
  cacheHit,

  /// A request started.
  fetchStarted,

  /// A read joined a request that was already running.
  fetchJoined,

  /// A request finished and its value was accepted.
  fetchSucceeded,

  /// A request failed.
  fetchFailed,

  /// Nobody needed the request anymore, or it was replaced.
  fetchCancelled,

  /// A cancelled request finished anyway and its result was ignored.
  lateResultDiscarded,

  /// A cached value reached its maximum age.
  expired,

  /// An unused cached value was removed.
  evicted,
}

/// A diagnostic event. It never holds keys, scopes, values or error text.
@immutable
final class DataEvent {
  /// Creates an event.
  const DataEvent({
    required this.kind,
    required this.timestamp,
    this.label,
    this.duration,
  });

  /// What happened.
  final DataEventKind kind;

  /// When it happened, on the client clock's `elapsed` timeline.
  final Duration timestamp;

  /// The query's label, if it has one.
  final String? label;

  /// How long the request ran, for events that end one.
  final Duration? duration;

  @override
  String toString() =>
      'DataEvent(${kind.name}${label == null ? '' : ', $label'})';
}

/// Receives diagnostic events.
///
/// Events arrive after the change they describe. An observer cannot affect a
/// client: anything it throws is ignored.
abstract interface class DataObserver {
  /// Called once for each event.
  void onEvent(DataEvent event);
}
