import 'package:headwater/headwater.dart';

import 'recorded_event.dart';

/// How some durations are spread.
final class Spread {
  Spread._(this._sorted);

  /// Describes [durations].
  factory Spread.of(Iterable<Duration> durations) =>
      Spread._(durations.toList()..sort());

  final List<Duration> _sorted;

  /// How many there are.
  int get count => _sorted.length;

  /// The value that half of them do not exceed, or `null` if there are none.
  Duration? get median => at(0.5);

  /// The value that 95 of 100 do not exceed, or `null` if there are none.
  Duration? get p95 => at(0.95);

  /// The value that the given [share] does not exceed.
  Duration? at(double share) => _sorted.isEmpty
      ? null
      : _sorted[((_sorted.length * share).ceil() - 1).clamp(
          0,
          _sorted.length - 1,
        )];
}

/// The recorded events of one request or write.
final class DataTrace {
  DataTrace._(this.id, this.events);

  /// Groups [events] by request, in the order they began.
  static List<DataTrace> group(Iterable<RecordedEvent> events) {
    final traces = <int, DataTrace>{};
    for (final recorded in events) {
      final id = recorded.event.trace;
      if (id == null) continue;
      (traces[id] ??= DataTrace._(id, [])).events.add(recorded);
    }
    return traces.values.toList();
  }

  /// See [DataEvent.trace].
  final int id;

  /// The events, oldest first.
  final List<RecordedEvent> events;

  T? _first<T extends Object>(T? Function(DataEvent event) read) {
    for (final recorded in events) {
      if (read(recorded.event) case final value?) return value;
    }
    return null;
  }

  /// The label of the query or write.
  String? get label => _first((event) => event.label);

  /// The request that needed this one.
  int? get parent => _first((event) => event.parent);

  /// Why it was needed. `null` for writes, and if the start is not recorded.
  DataCause? get cause => _first((event) => event.cause);

  /// The number of the query.
  int? get query => _first((event) => event.query);

  /// When its first recorded event happened.
  Duration get startedAt => events.first.event.timestamp;

  /// How often it was sent.
  int get sent => events.where((e) => _sent.contains(e.event.kind)).length;

  /// How many other reads used its result.
  int get joined => events
      .where((recorded) => recorded.event.kind == DataEventKind.fetchJoined)
      .length;

  /// How long it waited for its turn, over all tries.
  Duration get waited => events
      .where((recorded) => _sent.contains(recorded.event.kind))
      .fold(
        Duration.zero,
        (sum, recorded) => sum + (recorded.event.duration ?? Duration.zero),
      );

  /// The event that ended it, or `null` while it runs.
  DataEvent? get end =>
      _first((event) => _ends.contains(event.kind) ? event : null);

  /// Why the last try failed, or `null` if it did not.
  String? get reason => events.last.event.reason;

  static const _sent = {DataEventKind.fetchSent, DataEventKind.mutationSent};

  static const _ends = {
    DataEventKind.fetchSucceeded,
    DataEventKind.fetchFailed,
    DataEventKind.fetchCancelled,
    DataEventKind.mutationConfirmed,
    DataEventKind.mutationRejected,
    DataEventKind.mutationUncertain,
    DataEventKind.mutationCancelled,
    DataEventKind.syncConfirmed,
    DataEventKind.syncRejected,
  };
}

/// Numbers about recorded events. They cover only what the recording still
/// holds.
final class DataSummary {
  DataSummary._(
    this._kinds,
    this.causes,
    this.reasons,
    this.firstLoads,
    this.refreshes,
    this.waits,
  );

  /// Counts [events].
  factory DataSummary.of(Iterable<RecordedEvent> events) {
    final kinds = <DataEventKind, int>{};
    final causes = <DataCause, int>{};
    final reasons = <String, int>{};
    void count<K>(Map<K, int> counts, K key) =>
        counts[key] = (counts[key] ?? 0) + 1;
    final waits = <Duration>[];
    final causeOf = <int, DataCause>{};
    final first = <Duration>[];
    final refreshes = <Duration>[];
    for (final RecordedEvent(:event) in events) {
      count(kinds, event.kind);
      final DataEvent(:cause, :trace, :reason, :duration) = event;
      if (cause != null) {
        count(causes, cause);
        if (trace != null) causeOf[trace] = cause;
      }
      switch (event.kind) {
        case DataEventKind.fetchSent || DataEventKind.mutationSent:
          waits.add(duration ?? Duration.zero);
        case DataEventKind.fetchFailed ||
            DataEventKind.fetchRetryScheduled ||
            DataEventKind.mutationRejected ||
            DataEventKind.mutationUncertain ||
            DataEventKind.mutationRetryScheduled ||
            DataEventKind.syncRetryScheduled ||
            DataEventKind.syncPullFailed:
          if (reason != null) count(reasons, reason);
        case DataEventKind.fetchSucceeded when duration != null:
          // Without the start, nobody knows which one it was.
          final cause = causeOf[trace];
          if (cause == null) break;
          (cause == DataCause.missing ? first : refreshes).add(duration);
        default:
      }
    }
    return DataSummary._(
      kinds,
      causes,
      reasons,
      Spread.of(first),
      Spread.of(refreshes),
      Spread.of(waits),
    );
  }

  final Map<DataEventKind, int> _kinds;

  /// How many requests started, by cause.
  final Map<DataCause, int> causes;

  /// How many tries failed, by [DataEvent.reason].
  final Map<String, int> reasons;

  /// How long requests took for data that was not there yet.
  final Spread firstLoads;

  /// How long requests took for data that was there, but had to be confirmed.
  final Spread refreshes;

  /// How long requests waited for their turn.
  final Spread waits;

  /// How many events of [kind] there were.
  int count(DataEventKind kind) => _kinds[kind] ?? 0;

  /// How many reads were answered from memory.
  int get served => count(DataEventKind.cacheHit);

  /// How many reads used a request that was running already.
  int get joined => count(DataEventKind.fetchJoined);

  /// How often a read was sent, with repeats.
  int get sent => count(DataEventKind.fetchSent);

  /// The share of reads that needed no request of their own, or `null` if there
  /// were none.
  ///
  /// This is an estimate: a request that a listener or a poll started counts as
  /// one read.
  double? get savedShare {
    final saved = served + joined;
    final all = saved + count(DataEventKind.fetchStarted);
    return all == 0 ? null : saved / all;
  }
}
