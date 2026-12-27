import 'dart:async';
import 'dart:collection';

import 'package:headwater/headwater.dart';
import 'package:meta/meta.dart';

part 'buffer.dart';
part 'session.dart';
part 'topic.dart';

/// Keeps topics connected while someone listens to them.
///
/// Create one for each client and keep it as long as the client. It follows
/// [DataClient.changeScope], [DataClient.revalidate] and [DataClient.close].
///
/// ```dart
/// final live = LiveHub(client);
/// live.watch(prices).listen((state) => show(state.valueOrNull));
/// ```
final class LiveHub implements ClientExtension, Inspectable {
  /// Creates a hub for [client].
  ///
  /// [maxEvents] and [maxBytes] limit what all topics together may have
  /// waiting. If there is more, the topic with the most waiting events gives
  /// them up and loads its data again.
  LiveHub(this.client, {this.maxEvents = 32768, int? maxBytes})
    : maxBytes = maxBytes ?? 32 * 1024 * 1024 {
    if (maxEvents < 1 || this.maxBytes < 1) {
      throw const ConfigurationFailure(
        'maxEvents and maxBytes must be at least 1.',
      );
    }
    _link = client.attach(this);
  }

  /// The client whose scope the topics belong to.
  final DataClient client;

  /// How many events of all topics may wait.
  final int maxEvents;

  /// How many bytes of all topics may wait, according to [LiveEvent.size].
  final int maxBytes;

  late final ClientLink _link;
  final Map<QueryKey, _Session<Object?, Object?>> _sessions = {};
  final _Load _load = _Load();
  bool _isClosed = false;

  /// Follows [topic].
  ///
  /// Each listener first receives the current state, then the newest one at
  /// most once per [LivePolicy.publishInterval]. All listeners of a topic share
  /// its connection and value. While a listener is paused it keeps only the
  /// newest state, and the topic goes on.
  ///
  /// On [DataClient.changeScope] listeners receive an empty state with a
  /// [ScopeChangedFailure], and the stream ends.
  Stream<LiveState<S>> watch<S, E>(LiveTopic<S, E> topic) => topic._watch(this);

  /// What is known about [topic] now, without connecting.
  LiveState<S> peek<S, E>(LiveTopic<S, E> topic) {
    final session = _sessions[topic.key];
    if (session == null) return LiveState<S>.empty();
    return _typed(session, topic)._state;
  }

  /// Numbers for each topic, for diagnostics and tests.
  Map<QueryKey, LiveStats> get stats => {
    for (final session in _sessions.values)
      session.topic.key: session._readStats(),
  };

  /// How many events are waiting now, in all topics.
  int get waitingEvents => _load.events;

  /// Ends all topics. The client stays open.
  void close() {
    if (_isClosed) return;
    _isClosed = true;
    _link.detach();
    _endAll(const ClosedFailure());
  }

  _Session<S, E> _open<S, E>(LiveTopic<S, E> topic) {
    if (_isClosed || client.isClosed) throw const ClosedFailure();
    final session = _sessions[topic.key];
    if (session != null) {
      final typed = _typed(session, topic);
      if (topic.delivery != typed.topic.delivery) {
        throw const ConfigurationFailure(
          'Topics with the same key must have the same delivery.',
        );
      }
      return typed;
    }
    final started = topic._start(this);
    _sessions[topic.key] = started;
    return started;
  }

  _Session<S, E> _typed<S, E>(
    _Session<Object?, Object?> session,
    LiveTopic<S, E> topic,
  ) {
    if (session is _Session<S, E>) return session;
    throw const ConfigurationFailure(
      'Topics with the same key must have the same types.',
    );
  }

  void _endAll(DataFailure reason) {
    for (final session in _sessions.values.toList()) {
      session._end(reason);
    }
  }

  /// Makes room if all topics together have too much waiting.
  void _limit() {
    while (_load.events > maxEvents || _load.bytes > maxBytes) {
      final byEvents = _load.events > maxEvents;
      int waiting(_Session<Object?, Object?> session) =>
          byEvents ? session._load.events : session._load.bytes;
      final largest = _sessions.values.reduce(
        (a, b) => waiting(b) > waiting(a) ? b : a,
      );
      if (waiting(largest) == 0) return;
      largest._relieve();
    }
  }

  @override
  Inspection inspect() => Inspection(
    'live',
    facts: {'topics': _sessions.length, 'waitingEvents': waitingEvents},
    items: [
      for (final session in _sessions.values)
        if (session._readStats() case final stats)
          {
            'label': ?session.topic.label,
            'status': stats.status.name,
            'listeners': stats.listeners,
            'received': stats.received,
            'applied': stats.applied,
            'replaced': stats.replaced,
            'duplicates': stats.duplicates,
            'gaps': stats.gaps,
            'loads': stats.loads,
            'overflows': stats.overflows,
            'shown': stats.published,
            'waiting': stats.waitingEvents,
            'mostWaiting': stats.maxWaitingEvents,
            'longestDelayMs': stats.maxDelay.inMilliseconds,
            'lastRecoveryMs': ?stats.lastRecovery?.inMilliseconds,
          },
    ],
  );

  @override
  @internal
  void scopeChanged() => _endAll(const ScopeChangedFailure());

  @override
  @internal
  void revalidate(Duration delay) {
    for (final session in _sessions.values.toList()) {
      session._tryAgain(delay);
    }
  }

  @override
  @internal
  void clientClosed() {
    _isClosed = true;
    _endAll(const ClosedFailure());
  }
}

/// What a topic did since it was opened.
final class LiveStats {
  const LiveStats._({
    required this.status,
    required this.listeners,
    required this.connections,
    required this.received,
    required this.applied,
    required this.replaced,
    required this.duplicates,
    required this.gaps,
    required this.loads,
    required this.overflows,
    required this.published,
    required this.waitingEvents,
    required this.maxWaitingEvents,
    required this.maxWaitingBytes,
    required this.maxDelay,
    required this.lastRecovery,
  });

  /// See [LiveState.status].
  final LiveStatus status;

  /// How many listeners there are.
  final int listeners;

  /// How often it connected.
  final int connections;

  /// Events that arrived.
  final int received;

  /// Events that were applied or handed on.
  final int applied;

  /// Events that a newer one replaced before they were applied.
  final int replaced;

  /// Events that were ignored because they had been received before, or because
  /// loaded data had them already.
  final int duplicates;

  /// How often an event was missing.
  final int gaps;

  /// How often data was loaded.
  final int loads;

  /// How often waiting events were given up because there were too many.
  final int overflows;

  /// How often listeners got a new state.
  final int published;

  /// Events that are waiting now.
  final int waitingEvents;

  /// The most events that were waiting at once.
  final int maxWaitingEvents;

  /// The most bytes that were waiting at once.
  final int maxWaitingBytes;

  /// The longest time from the arrival of an event until it was applied, while
  /// nothing was missing.
  final Duration maxDelay;

  /// How long it took the last time until nothing was missing anymore.
  final Duration? lastRecovery;

  @override
  String toString() =>
      'LiveStats(${status.name}, listeners: $listeners, received: $received, '
      'applied: $applied, replaced: $replaced, duplicates: $duplicates, '
      'gaps: $gaps, loads: $loads, overflows: $overflows, '
      'published: $published, most waiting: $maxWaitingEvents)';
}
