part of 'hub.dart';

/// What the events of a topic mean.
enum LiveDelivery {
  /// Each event holds the whole newest value of the thing that
  /// [LiveEvent.id] names, such as a price. Only the last one counts, so
  /// values in between can be skipped.
  latest,

  /// Every event counts and they are applied in order, such as changes to a
  /// quantity. None is skipped and none is applied twice.
  every,
}

/// How a topic connects, recovers and limits its work.
final class LivePolicy {
  /// Creates a policy.
  const LivePolicy({
    this.publishInterval = const Duration(milliseconds: 100),
    this.maxEvents = 4096,
    this.maxBytes = 4 * 1024 * 1024,
    this.linger = const Duration(seconds: 10),
    this.gapWait = const Duration(milliseconds: 250),
    this.maxRecoveries = 5,
    this.recoveryDelay = const Duration(milliseconds: 500),
    this.degradedRetry = const Duration(minutes: 1),
    this.reconnectDelay = const Duration(milliseconds: 500),
    this.maxReconnectDelay = const Duration(seconds: 30),
    this.connectTimeout = const Duration(seconds: 30),
    this.loadTimeout = const Duration(seconds: 30),
    this.idleTimeout,
  });

  /// The shortest time between two updates to listeners. Events in between are
  /// applied together.
  final Duration publishInterval;

  /// How many events may wait to be applied.
  final int maxEvents;

  /// How many bytes may wait to be applied, according to [LiveEvent.size].
  final int maxBytes;

  /// How long a topic stays connected without listeners.
  final Duration linger;

  /// How long to wait for a missing event that may only be late.
  final Duration gapWait;

  /// How often to load missing data in a row before the topic is
  /// [LiveStatus.degraded].
  final int maxRecoveries;

  /// The wait after the first failed load. It doubles for each later one.
  final Duration recoveryDelay;

  /// How long a degraded topic waits before it tries again.
  final Duration degradedRetry;

  /// The wait before the first new connection. It doubles for each later one.
  /// All waits are shortened by a random part, up to half.
  final Duration reconnectDelay;

  /// The longest wait between connections.
  final Duration maxReconnectDelay;

  /// How long a connection may take until it is ready.
  final Duration connectTimeout;

  /// How long one load may take.
  final Duration loadTimeout;

  /// How long nothing may arrive before the connection counts as lost. Set it
  /// only if the source sends a [LiveHeartbeat] more often than that.
  final Duration? idleTimeout;

  void _validate() {
    if (maxEvents < 1 || maxBytes < 1 || maxRecoveries < 1) {
      throw const ConfigurationFailure(
        'maxEvents, maxBytes and maxRecoveries must be at least 1.',
      );
    }
    final waits = [
      publishInterval,
      degradedRetry,
      recoveryDelay,
      reconnectDelay,
      maxReconnectDelay,
      connectTimeout,
      loadTimeout,
      ?idleTimeout,
    ];
    if (waits.any((wait) => wait <= Duration.zero) ||
        linger.isNegative ||
        gapWait.isNegative) {
      throw const ConfigurationFailure(
        'The times of a LivePolicy must be longer than zero. Only linger and '
        'gapWait can be zero.',
      );
    }
  }
}

/// Data that was loaded to start a topic or to fill a gap.
final class LiveSnapshot<S> {
  /// Creates a snapshot that contains every event up to [through].
  ///
  /// The server must read [through] together with the data. Leave it out only
  /// if there is no such number.
  const LiveSnapshot(this.value, {this.through});

  /// The data.
  final S value;

  /// The position of the last event that [value] contains.
  final int? through;
}

/// Something to follow. Create topics once and reuse them, or give equal keys:
/// topics with equal keys share one subscription.
sealed class LiveTopic<S, E> {
  LiveTopic._({
    required this.key,
    required this.source,
    required this.delivery,
    required this.policy,
    required this.label,
  }) {
    policy._validate();
  }

  /// Identifies the topic.
  final QueryKey key;

  /// Where the events come from.
  final LiveSource<E> source;

  /// What the events mean.
  final LiveDelivery delivery;

  /// How the topic connects, recovers and limits its work.
  final LivePolicy policy;

  /// A name for diagnostic events. Use a constant without private data.
  final String? label;

  Future<LiveSnapshot<S>> _load(QueryContext context);

  // These are here because a caller may know the topic by wider types.
  _Session<S, E> _start(LiveHub hub) => _Session<S, E>(hub, this);

  Stream<LiveState<S>> _watch(LiveHub hub) =>
      Stream<LiveState<S>>.multi((controller) {
        try {
          hub._open(this)._listen(controller);
        } on DataFailure catch (failure, stack) {
          controller
            ..addError(failure, stack)
            ..close();
        }
      });
}

/// A value that events keep up to date.
///
/// ```dart
/// final book = LiveView<OrderBook, BookChange>(
///   key: QueryKey(['book', 'AAPL']),
///   source: socket.topic('book/AAPL', decode: BookChange.fromJson),
///   delivery: LiveDelivery.every,
///   load: (context) async {
///     final book = await api.book('AAPL');
///     return LiveSnapshot(book, through: book.sequence);
///   },
///   apply: (book, events) => book.withChanges(events),
/// );
/// ```
final class LiveView<S, E> extends LiveTopic<S, E> {
  /// Creates a view.
  LiveView({
    required super.key,
    required super.source,
    required this.load,
    required this.apply,
    required super.delivery,
    super.policy = const LivePolicy(),
    super.label,
  }) : super._();

  /// Loads the whole value. It is called after the subscription is active, and
  /// again when events are missing.
  final FutureOr<LiveSnapshot<S>> Function(QueryContext context) load;

  /// Returns the value with `events` applied, in their order.
  ///
  /// It must not have side effects or change `value`.
  final S Function(S value, List<LiveEvent<E>> events) apply;

  @override
  Future<LiveSnapshot<S>> _load(QueryContext context) async => load(context);
}

/// Hands events to your code, for example to update shared records.
///
/// ```dart
/// final changes = LiveFeed<ProductChange>(
///   key: QueryKey(['product changes']),
///   source: socket.topic('products', decode: ProductChange.fromJson),
///   delivery: LiveDelivery.latest,
///   onEvents: (context, events) => records.commit([
///     for (final event in events) products.put(event.data.product),
///   ]),
///   reload: (context) {
///     client.invalidateTags({'products'});
///     return null;
///   },
/// );
/// ```
final class LiveFeed<E> extends LiveTopic<void, E> {
  /// Creates a feed.
  LiveFeed({
    required super.key,
    required super.source,
    required this.onEvents,
    required this.reload,
    required super.delivery,
    super.policy = const LivePolicy(),
    super.label,
  }) : super._();

  /// Takes the next events, in order.
  ///
  /// If it returns a future, later events wait for it. If it fails, the events
  /// count as missing.
  final FutureOr<void> Function(LiveContext context, List<LiveEvent<E>> events)
  onEvents;

  /// Gets everything that events may have changed, because some are missing.
  /// Also called once after the topic connects for the first time.
  ///
  /// Return the position of the last event that the new data contains, or
  /// `null` if it is not known. Then events that arrive meanwhile are handed on
  /// even if the data has them already, so applying one twice must be harmless.
  final FutureOr<int?> Function(QueryContext context) reload;

  @override
  Future<LiveSnapshot<void>> _load(QueryContext context) async =>
      LiveSnapshot(null, through: await reload(context));
}

/// What [LiveFeed.onEvents] knows about the events.
final class LiveContext {
  const LiveContext._(this.scope, this.cancelSignal);

  /// Whose events these are.
  final DataScope scope;

  /// Triggers when the topic ends, for example because the user signed out.
  /// Check it before you save something after waiting.
  final CancelSignal cancelSignal;
}

/// How reliable a topic is right now.
enum LiveStatus {
  /// There is no connection. A new one is made, or waits for its turn.
  connecting,

  /// Connected, but some changes are missing and are being loaded.
  recovering,

  /// Connected, and nothing is missing.
  live,

  /// Connected, but the source does not number its events, so a missing one
  /// would not be noticed.
  unverified,

  /// Changes are missing and loading them failed. It is tried again now and
  /// then, except after an [AccessFailure] or a [ConfigurationFailure].
  degraded,
}

/// Everything known about a topic at one moment.
@immutable
final class LiveState<S> {
  /// Creates a state.
  const LiveState({
    required this.value,
    required this.status,
    this.failure,
    this.position,
    this.revision = 0,
  });

  /// A state without a value.
  const LiveState.empty({this.failure})
    : value = const Absent(),
      status = LiveStatus.connecting,
      position = null,
      revision = 0;

  /// The newest value, or [Absent]. It always matches one moment on the
  /// server, but it is out of date unless [isCurrent].
  final DataValue<S> value;

  /// How reliable the topic is.
  final LiveStatus status;

  /// The last problem. It is cleared when the topic is healthy again.
  final DataFailure? failure;

  /// [value] contains every event up to this position.
  final int? position;

  /// Increases each time [value] changes.
  final int revision;

  /// Whether nothing is known to be missing.
  bool get isCurrent =>
      status == LiveStatus.live || status == LiveStatus.unverified;

  /// Whether there is a value, including a `null` one.
  bool get hasValue => value is Present<S>;

  /// The value, or `null` if there is none.
  S? get valueOrNull => switch (value) {
    Present(:final value) => value,
    Absent() => null,
  };

  bool _sameAs(LiveState<S>? other) =>
      other != null &&
      other.revision == revision &&
      other.status == status &&
      other.failure == failure &&
      other.position == position;

  /// Leaves the value out, because it can be private.
  @override
  String toString() =>
      'LiveState($value, ${status.name}'
      '${position == null ? '' : ', through $position'}'
      '${failure == null ? '' : ', $failure'})';
}
