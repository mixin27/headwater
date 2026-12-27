import 'package:meta/meta.dart';

/// What happened inside a client.
enum DataEventKind {
  /// A read was answered from memory.
  cacheHit,

  /// A value was read from disk.
  restored,

  /// Reading or saving on disk failed. The value is loaded from its source, or
  /// kept in memory only.
  storageFailed,

  /// A request was needed. It may still wait for its turn.
  fetchStarted,

  /// The function of a request was called. It has its place in the queue.
  fetchSent,

  /// A request failed and will be tried again.
  fetchRetryScheduled,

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

  /// A write was accepted for sending.
  mutationStarted,

  /// The function of a write was called. It has its place in the queue.
  mutationSent,

  /// A write failed and will be sent again.
  mutationRetryScheduled,

  /// The server confirmed a write.
  mutationConfirmed,

  /// A write had no effect.
  mutationRejected,

  /// It is not known whether a write had an effect.
  mutationUncertain,

  /// A write was cancelled before it was sent.
  mutationCancelled,

  /// A live topic is connected.
  liveConnected,

  /// A live topic lost its connection and will connect again.
  liveDisconnected,

  /// A live topic noticed that events are missing.
  liveGap,

  /// A live topic has everything again after it connected or missed events.
  liveRecovered,

  /// A live topic could not get what it missed.
  liveDegraded,

  /// A write was saved on this device, to be sent later.
  syncQueued,

  /// The server accepted a saved write.
  syncConfirmed,

  /// A saved write could not be sent, and will be tried again.
  syncRetryScheduled,

  /// The server refused a saved write.
  syncRejected,

  /// A saved write met a change by someone else.
  syncConflict,

  /// It is not known whether a saved write had an effect.
  syncUncertain,

  /// Changes from the server were read up to the newest one.
  syncPulled,

  /// Changes from the server could not be read.
  syncPullFailed,

  /// The server no longer knew how far changes were read, so everything is read
  /// again.
  syncRebuildStarted,

  /// The client changed how many requests of a group it sends at once.
  limitChanged,
}

/// Why a request was needed.
enum DataCause {
  /// There was no value.
  missing,

  /// The value was old.
  stale,

  /// The value was marked as out of date.
  invalidated,

  /// The value reached its maximum age while someone watched it.
  expired,

  /// A read asked for the current value.
  requested,

  /// The query never uses cached values.
  uncached,

  /// It was loaded ahead of time.
  prefetch,

  /// It was time to load a polled query again.
  poll,

  /// The app returned or the connection came back.
  reconnected,

  /// A shared record changed while the value was loading.
  recordsChanged,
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
    this.trace,
    this.parent,
    this.query,
    this.cause,
    this.attempt,
    this.reason,
    this.count,
  });

  /// What happened.
  final DataEventKind kind;

  /// When it happened, on the client clock's `elapsed` timeline.
  final Duration timestamp;

  /// The query's label, if it has one.
  final String? label;

  /// How long the request ran, for events that end one. For events that send
  /// one, how long it waited for its turn.
  final Duration? duration;

  /// Connects the events of one request or write. It is a number that means
  /// nothing outside of this client, and the server never receives it.
  final int? trace;

  /// The [trace] of the request that needed this one.
  final int? parent;

  /// Tells queries apart, also those with the same label. It is a number that
  /// means nothing outside of this client.
  final int? query;

  /// Why a request was started.
  final DataCause? cause;

  /// Which try this was, starting with 1.
  final int? attempt;

  /// A fixed word for why something failed or ended, such as `timeout`. It never
  /// comes from a server.
  final String? reason;

  /// A number that belongs to the event, such as a new limit.
  final int? count;

  @override
  String toString() {
    final details = [
      kind.name,
      ?label,
      if (query != null) 'query $query',
      if (trace != null) 'trace $trace',
      if (parent != null) 'parent $parent',
      ?cause?.name,
      if (attempt != null) 'attempt $attempt',
      ?reason,
      if (count != null) 'count $count',
      if (duration != null) '${duration!.inMicroseconds / 1000} ms',
    ];
    return 'DataEvent(${details.join(', ')})';
  }
}

/// Receives diagnostic events.
///
/// Events arrive after the change they describe. An observer cannot affect a
/// client: anything it throws is ignored.
abstract interface class DataObserver {
  /// Called once for each event.
  void onEvent(DataEvent event);
}
