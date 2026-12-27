part of 'hub.dart';

/// One attempt to stay connected. Anything that arrives from a link that is no
/// longer the session's current one is ignored.
final class _Link<E> {
  // Cancelled in [close].
  // ignore: cancel_subscriptions
  StreamSubscription<LiveSignal<E>>? subscription;
  Timer? timer;
  bool isReady = false;
  bool isPaused = false;
  Duration lastSeen = Duration.zero;

  /// Whether the source is repeating what was missed.
  bool isReplaying = false;

  /// When the topic was last healthy for the first time on this link.
  Duration? healthySince;

  void close() {
    timer?.cancel();
    final subscription = this.subscription;
    this.subscription = null;
    if (subscription == null) return;
    subscription
      ..onData(null)
      ..onError((_) {})
      ..onDone(null);
    unawaited(subscription.cancel().then((_) {}, onError: (_) {}));
  }
}

/// What the session does about changes that it may not have.
enum _Phase {
  /// There is no connection, or it is not ready.
  offline,

  /// Events are applied as they arrive. Some may be held because an earlier
  /// one is missing.
  following,

  /// Data is being loaded. All events are held.
  loading,

  /// Loading failed and is tried again later. All events are held.
  waiting,

  /// Nothing is tried until someone asks for it.
  stopped,
}

/// The state of one topic in one scope.
final class _Session<S, E> {
  _Session(this.hub, this.topic) : scope = hub.client.scope {
    _connect();
  }

  final LiveHub hub;
  final LiveTopic<S, E> topic;
  final DataScope scope;

  late final LivePolicy policy = topic.policy;
  late final bool _coalesces = topic.delivery == LiveDelivery.latest;
  late final _Load _load = _Load(hub._load);
  late final _Pending<E> _pending = _Pending(_load, coalesces: _coalesces);
  late final _Held<E> _held = _Held(_load, coalesces: _coalesces);
  final CancelController _ended = CancelController();
  bool _isEnded = false;

  final Set<_Listener<S>> _listeners = {};
  Timer? _lingerTimer;

  // The value.
  DataValue<S> _value = Absent<S>();
  int _revision = 0;
  DataFailure? _failure;

  // The connection.
  _Link<E>? _link;
  Timer? _reconnectTimer;
  int _lostLinks = 0;
  bool _wasRefused = false;

  // What was received.
  _Phase _phase = _Phase.offline;

  /// The last event in an unbroken row, waiting ones included.
  int? _received;

  /// The last event in [_value], or that was handed on.
  int? _applied;

  /// The newest event that the server is known to have.
  int? _target;
  Object? _epoch;

  /// Whether the source sent an event without a position.
  bool _isUnnumbered = false;

  /// IDs of recent events without a position, to ignore repeated ones.
  final LinkedHashSet<Object> _seen = LinkedHashSet();

  // Recovery.

  /// Whether data was loaded at least once in this numbering.
  bool _hasBase = false;
  Timer? _gapTimer;
  Timer? _retryTimer;
  ReadHandle<LiveSnapshot<S>>? _loading;

  /// Whether held events were given up while data was loading.
  bool _lostHeld = false;
  int _attempts = 0;
  bool _isDegraded = false;

  /// Where the source was last asked to repeat events. It gets one chance.
  int? _resumedAt;
  Duration? _lastLoad;
  int _failedBatches = 0;
  Duration? _unhealthySince;

  // Applying and publishing.
  Timer? _tickTimer;
  Duration? _lastTick;
  Duration? _waitingSince;
  bool _isHandingOver = false;
  LiveState<S>? _published;

  // Statistics.
  int _connections = 0;
  int _receivedCount = 0;
  int _appliedCount = 0;
  int _replaced = 0;
  int _duplicates = 0;
  int _gaps = 0;
  int _loads = 0;
  int _overflows = 0;
  int _publishedCount = 0;
  Duration _maxDelay = Duration.zero;
  Duration? _lastRecovery;

  Clock get _clock => hub._link.clock;

  LiveStatus get _status => switch (_phase) {
    _Phase.stopped => LiveStatus.degraded,
    _Phase.offline => LiveStatus.connecting,
    _ when _isDegraded => LiveStatus.degraded,
    _Phase.following when _isComplete =>
      _received == null || _isUnnumbered
          ? LiveStatus.unverified
          : LiveStatus.live,
    _ => LiveStatus.recovering,
  };

  /// Whether every event that the server is known to have was received.
  bool get _isComplete {
    if (!_held.isEmpty) return false;
    final target = _target, received = _received;
    return target == null || (received != null && received >= target);
  }

  LiveState<S> get _state => LiveState(
    value: _value,
    status: _status,
    failure: _failure,
    position: _applied,
    revision: _revision,
  );

  // Listeners

  void _listen(MultiStreamController<LiveState<S>> controller) {
    _lingerTimer?.cancel();
    _lingerTimer = null;
    final listener = _Listener(controller);
    _listeners.add(listener);
    controller
      ..onResume = listener.flush
      ..onCancel = () {
        if (_listeners.remove(listener) && _listeners.isEmpty) _lingerAlone();
      };
    listener.send(_state);
  }

  void _lingerAlone() {
    if (_isEnded) return;
    if (policy.linger == Duration.zero) return _end(null);
    _lingerTimer = _clock.schedule(policy.linger, () => _end(null));
  }

  /// Ends everything at once. Nothing has an effect after this.
  void _end(DataFailure? reason) {
    if (_isEnded) return;
    _isEnded = true;
    _ended.cancel();
    hub._sessions.remove(topic.key);
    _dropLink();
    _lingerTimer?.cancel();
    _reconnectTimer?.cancel();
    _tickTimer?.cancel();
    _pending.clear();
    _value = Absent<S>();
    for (final listener in _listeners.toList()) {
      listener.held = null;
      if (reason is ScopeChangedFailure) {
        // Clears the old user's data from the screen.
        listener.controller.add(LiveState<S>.empty(failure: reason));
      }
      listener.controller.close();
    }
    _listeners.clear();
  }

  // The connection

  void _connect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final link = _link = _Link<E>();
    link.timer = _clock.schedule(policy.connectTimeout, () {
      _lose(link, const TransportFailure(TransportProblem.timeout));
    });
    // Later, so the source never runs inside a change.
    scheduleMicrotask(() {
      if (!identical(_link, link)) return;
      try {
        // ignore: cancel_subscriptions
        final subscription = link.subscription = topic.source
            .open(LiveRequest(scope: scope, after: _hasBase ? _received : null))
            .listen(null);
        subscription
          ..onData((signal) => _onSignal(link, signal))
          ..onError((Object error, StackTrace stack) {
            _lose(link, _describe(error, stack));
          })
          ..onDone(() {
            _lose(link, const TransportFailure(TransportProblem.interrupted));
          });
      } on Object catch (error, stack) {
        _lose(link, _describe(error, stack));
      }
    });
  }

  static DataFailure _describe(Object error, StackTrace stack) =>
      error is DataFailure ? error : FetchFailure(error, stack);

  /// Closes the connection and forgets what depended on it.
  void _dropLink() {
    _link?.close();
    _link = null;
    _stopRecovery();
    _held.clear();
    _phase = _Phase.offline;
  }

  void _stopRecovery() {
    _gapTimer?.cancel();
    _retryTimer?.cancel();
    _gapTimer = _retryTimer = null;
    final loading = _loading;
    _loading = null;
    loading?.cancel();
  }

  void _lose(_Link<E> link, DataFailure failure) {
    if (!identical(_link, link)) return;
    final wasReady = link.isReady;
    final healthySince = link.healthySince;
    if (healthySince != null &&
        _clock.elapsed() - healthySince >= policy.maxReconnectDelay) {
      // Only a connection that lasted shows that the server is fine.
      _lostLinks = 0;
    }
    _apply();
    if (_isEnded) return;
    _dropLink();
    _failure = failure;
    _markUnhealthy();
    if (wasReady) _emit(DataEventKind.liveDisconnected);
    if (failure is ConfigurationFailure) return _stop();
    if (failure is AccessFailure) {
      // An expired sign-in is worth one more try with new credentials.
      if (failure.problem == AccessProblem.forbidden || _wasRefused) {
        return _deny();
      }
      _wasRefused = true;
    }
    final delay = _backoff(
      policy.reconnectDelay,
      _lostLinks++,
      policy.maxReconnectDelay,
    );
    _reconnectTimer = _clock.schedule(delay, _connect);
    _changed();
  }

  Duration _backoff(Duration first, int earlier, Duration longest) {
    var delay = first;
    for (var i = 0; i < earlier && delay < longest; i++) {
      delay *= 2;
    }
    if (delay > longest) delay = longest;
    return delay * (0.5 + 0.5 * hub._link.random.nextDouble());
  }

  /// A user who lost access must not keep seeing the data.
  void _deny() {
    _value = Absent<S>();
    _revision++;
    _applied = null;
    _forgetNumbering();
    _pending.clear();
    _stop();
  }

  void _stop() {
    _dropLink();
    _phase = _Phase.stopped;
    _emit(DataEventKind.liveDegraded);
    _changed();
  }

  void _forgetNumbering() {
    _received = null;
    _target = null;
    _resumedAt = null;
    _hasBase = false;
    _isUnnumbered = false;
  }

  /// Watches for a connection that is dead without saying so.
  void _watchIdle(_Link<E> link) {
    final limit = policy.idleTimeout;
    link.timer?.cancel();
    if (limit == null) return;
    void check() {
      final idle = _clock.elapsed() - link.lastSeen;
      if (idle >= limit && !link.isPaused) {
        _lose(link, const TransportFailure(TransportProblem.timeout));
      } else {
        // One timer that looks again, instead of a new one for each event.
        link.timer = _clock.schedule(
          link.isPaused || idle >= limit ? limit : limit - idle,
          check,
        );
      }
    }

    link.timer = _clock.schedule(limit, check);
  }

  void _onSignal(_Link<E> link, LiveSignal<E> signal) {
    if (!identical(_link, link)) return;
    link.lastSeen = _clock.elapsed();
    if (!link.isReady) {
      link.isReady = true;
      _connections++;
      _emit(DataEventKind.liveConnected);
      _watchIdle(link);
      _onReady(signal is LiveReady<E> ? signal : LiveReady<E>());
      if (signal is LiveReady<E>) return;
    }
    switch (signal) {
      case LiveReady():
        // Some servers confirm twice.
        _expect(signal.position);
      case LiveHeartbeat():
        _expect(signal.position);
      case LiveEvent():
        _receivedCount++;
        _onEvent(link, signal);
    }
  }

  void _onReady(LiveReady<E> ready) {
    final epoch = ready.epoch;
    if (epoch != null) {
      if (_epoch != null && _epoch != epoch) _forgetNumbering();
      _epoch = epoch;
    }
    _wasRefused = false;
    _raiseTarget(ready.position);
    _markUnhealthy();
    final received = _received;
    if (_hasBase &&
        received != null &&
        (ready.resumed || ready.position == received)) {
      _phase = _Phase.following;
      _link!.isReplaying = ready.resumed;
      return _review();
    }
    _startLoad();
  }

  /// Notes that the server has events up to [position].
  void _expect(int? position) {
    if (position == null || _isUnnumbered) return;
    _raiseTarget(position);
    if (_phase == _Phase.following && _received != null) _review();
  }

  void _raiseTarget(int? position) {
    final target = _target;
    if (position != null && (target == null || position > target)) {
      _target = position;
    }
  }

  // Events

  void _onEvent(_Link<E> link, LiveEvent<E> event) {
    if (_coalesces && event.id == null) {
      _failure = const ConfigurationFailure(
        'Events of a topic with LiveDelivery.latest need an id.',
      );
      return _stop();
    }
    final position = event.position;
    if (position == null && !_isUnnumbered) {
      _isUnnumbered = true;
      _received = null;
      _target = null;
      if (!_held.isEmpty) {
        _held.clear();
        _lostHeld = true;
      }
    }
    final received = _received;
    if (!_isUnnumbered) {
      if (received != null && position! <= received) {
        _duplicates++;
        return;
      }
      _raiseTarget(position);
    }
    if (_phase == _Phase.waiting && _isDegraded && !_coalesces) {
      // Kept events would only take up memory until the next load.
      return;
    }
    if (_phase != _Phase.following) {
      _hold(event);
    } else if (_isUnnumbered) {
      _accept(_withoutPosition(event));
    } else {
      final follows =
          received == null ||
          event.first == received + 1 ||
          _coalesces && event.first! <= received;
      follows && _held.isEmpty ? _accept(event) : _hold(event);
      if (_unhealthySince != null || !_held.isEmpty) _review();
    }
    if (_isEnded) return;
    _checkLimits();
    _changed();
  }

  /// A source that numbers only some events cannot be trusted to number any.
  LiveEvent<E> _withoutPosition(LiveEvent<E> event) => event.position == null
      ? event
      : LiveEvent(event.data, id: event.id, size: event.size);

  /// Takes the next event in the row.
  void _accept(LiveEvent<E> event) {
    if (event.position == null) {
      final id = event.id;
      if (!_coalesces && id != null) {
        if (!_seen.add(id)) {
          _duplicates++;
          return;
        }
        if (_seen.length > policy.maxEvents) _seen.remove(_seen.first);
      }
    } else {
      _received = event.position;
    }
    _wait(event);
  }

  void _wait(LiveEvent<E> event) {
    if (_pending.isEmpty) _waitingSince = _clock.elapsed();
    if (_pending.add(event)) _replaced++;
  }

  void _hold(LiveEvent<E> event) {
    final held = _isUnnumbered ? _withoutPosition(event) : event;
    final newest = _held.last;
    final (isNew, replaced) = _held.add(held);
    if (!isNew) {
      _duplicates++;
      return;
    }
    if (replaced) _replaced++;
    // A newest value is right even if others are missing, so show it already.
    // It stays held, because the loaded data can be older.
    final position = held.position;
    if (_coalesces &&
        (topic is LiveFeed<E> ? _hasBase : _value is Present<S>) &&
        (position == null || newest == null || position > newest)) {
      _wait(held);
    }
  }

  // Recovery

  void _markUnhealthy() => _unhealthySince ??= _clock.elapsed();

  /// Continues with held events if possible, and decides what is missing.
  void _review() {
    if (_phase != _Phase.following) return;
    if (!_held.isEmpty) {
      final before = _received;
      final (events, reached) = _held.takeAfter(before);
      events.forEach(_accept);
      _received = reached;
    }
    if (_isComplete) return _markHealthy();
    if (_unhealthySince == null) {
      _markUnhealthy();
      _gaps++;
      _emit(DataEventKind.liveGap);
    }
    _changed();
    final gap = (_received, _held.isEmpty);
    if (_gapTimer != null && gap == _gapAt) return;
    // Something arrived, so the rest may follow.
    _gapAt = gap;
    _gapTimer?.cancel();
    final limit = _link!.isReplaying && _held.isEmpty
        ? policy.loadTimeout
        : policy.gapWait;
    if (limit == Duration.zero) return _recover();
    _gapTimer = _clock.schedule(limit, () {
      _gapTimer = null;
      _recover();
    });
  }

  /// What [_gapTimer] waits for: the last event before the gap, and whether
  /// there is none after it yet.
  (int?, bool)? _gapAt;

  void _markHealthy() {
    _gapTimer?.cancel();
    _gapTimer = null;
    _attempts = 0;
    _isDegraded = false;
    _failure = null;
    final since = _unhealthySince;
    final now = _clock.elapsed();
    _link!
      ..healthySince ??= now
      ..isReplaying = false;
    if (since == null) return;
    _unhealthySince = null;
    _lastRecovery = now - since;
    _emit(DataEventKind.liveRecovered);
    _changed();
  }

  /// Gets what is missing: from the source if it can repeat events, or else by
  /// loading everything.
  void _recover() {
    _gapTimer?.cancel();
    _gapTimer = null;
    final received = _received;
    if (topic.source.canResume &&
        _hasBase &&
        received != null &&
        received != _resumedAt) {
      _resumedAt = received;
      _apply();
      if (_isEnded || _phase != _Phase.following) return;
      _dropLink();
      _connect();
      return _changed();
    }
    // The last load did not help, so do not hurry.
    if (_attempts > 0) return _onLoadFailed(_inconclusive);
    final last = _lastLoad;
    final wait = last == null
        ? Duration.zero
        : last + policy.recoveryDelay - _clock.elapsed();
    if (wait <= Duration.zero) return _startLoad();
    _phase = _Phase.waiting;
    _retryTimer = _clock.schedule(wait, _startLoad);
    _changed();
  }

  void _startLoad() {
    _stopRecovery();
    _phase = _Phase.loading;
    _lostHeld = false;
    _loads++;
    _attempts++;
    _lastLoad = _clock.elapsed();
    // Whatever arrived before this is in the data that the server reads now.
    final covered = _target;
    if (_isUnnumbered && _needsProof) _held.clear();
    late final ReadHandle<LiveSnapshot<S>> handle;
    handle = _loading = hub.client.start(
      DataQuery<LiveSnapshot<S>>(
        key: topic.key,
        fetcher: topic._load,
        label: topic.label,
        policy: QueryPolicy(
          mode: ReadMode.noStore,
          timeout: policy.loadTimeout,
          retry: const RetryPolicy.none(),
        ),
      ),
      priority: RequestPriority.visible,
    );
    handle.result.then(
      (snapshot) {
        if (!identical(_loading, handle)) return;
        _loading = null;
        _onLoaded(snapshot, covered);
      },
      onError: (Object error, StackTrace stack) {
        if (!identical(_loading, handle)) return;
        _loading = null;
        _onLoadFailed(_describe(error, stack));
      },
    );
    _changed();
  }

  /// Whether applying an event that the value already has would be wrong.
  bool get _needsProof => topic is LiveView<S, E> && !_coalesces;

  void _onLoaded(LiveSnapshot<S> snapshot, int? covered) {
    final through = snapshot.through;
    if (through == null && _needsProof) {
      if (!_isUnnumbered && covered != null) {
        return _onLoadFailed(
          const ConfigurationFailure(
            'A LiveView with LiveDelivery.every and numbered events needs '
            'LiveSnapshot.through.',
          ),
        );
      }
      // Nobody can tell whether the data has these events already.
      if (_lostHeld || !_held.isEmpty) return _onLoadFailed(_inconclusive);
    }
    if (through == null && _lostHeld) return _onLoadFailed(_inconclusive);
    if (through != null &&
        !_isUnnumbered &&
        _received != null &&
        through < _received!) {
      // For example from a copy of the database that is behind.
      return _onLoadFailed(_inconclusive);
    }

    // Everything the loaded data does not have, as far as nothing is missing.
    final List<LiveEvent<E>> events;
    int? reached;
    if (_isUnnumbered) {
      events = _held.all;
      _held.clear();
    } else {
      final before = _held.length;
      final base = through ?? covered;
      events = [
        if (through == null && base != null) ..._held.takeThrough(base),
      ];
      final (next, end) = _held.takeAfter(base);
      events.addAll(next);
      reached = end;
      if (through != null) _duplicates += before - next.length - _held.length;
      // Newest values can be used although others are missing.
      if (_coalesces) events.addAll(_held.all);
    }

    if (topic case final LiveView<S, E> view) {
      try {
        _value = Present(
          events.isEmpty
              ? snapshot.value
              : view.apply(snapshot.value, List.unmodifiable(events)),
        );
      } on Object catch (error) {
        return _onLoadFailed(DataFormatFailure(cause: error));
      }
      _pending.clear();
      _revision++;
      _appliedCount += events.length;
      _applied = reached;
    } else {
      // The new data has these.
      if (through != null) _pending.clear();
      events.forEach(_accept);
      _applied = _pending.isEmpty ? reached : through ?? _applied;
    }
    _received = reached;
    _hasBase = true;
    _phase = _Phase.following;
    _failure = null;
    _review();
    _changed();
    _checkLimits();
  }

  /// The data loaded, but it cannot be joined with the events.
  static const _inconclusive = RejectedFailure(code: 'inconclusive');

  void _onLoadFailed(DataFailure failure) {
    _failure = failure;
    if (failure is AccessFailure) return _deny();
    if (failure is ConfigurationFailure) return _stop();
    _phase = _Phase.waiting;
    final Duration delay;
    if (_attempts >= policy.maxRecoveries) {
      if (!_isDegraded) _emit(DataEventKind.liveDegraded);
      _isDegraded = true;
      delay = policy.degradedRetry;
      if (!_coalesces) _held.clear();
    } else {
      delay = _backoff(
        policy.recoveryDelay,
        _attempts - 1,
        policy.maxReconnectDelay,
      );
    }
    _retryTimer = _clock.schedule(delay, _startLoad);
    _changed();
  }

  /// Someone has reason to believe that it may work now.
  void _tryAgain(Duration delay) {
    switch (_phase) {
      case _Phase.offline when _reconnectTimer != null:
        _reconnectTimer!.cancel();
        _reconnectTimer = _clock.schedule(delay, _connect);
      case _Phase.waiting:
        _retryTimer?.cancel();
        _retryTimer = _clock.schedule(delay, _startLoad);
      case _Phase.stopped when _reconnectTimer == null:
        _wasRefused = false;
        _attempts = 0;
        _isDegraded = false;
        _reconnectTimer = _clock.schedule(delay, () {
          _phase = _Phase.offline;
          _connect();
          _changed();
        });
      case _:
        break;
    }
  }

  // Limits

  bool get _isOverLimit =>
      _load.events > policy.maxEvents || _load.bytes > policy.maxBytes;

  void _checkLimits() {
    if (_isOverLimit) _relieve();
    hub._limit();
    if (_isEnded) return;
    final link = _link;
    if (link != null &&
        link.isPaused &&
        _load.events <= policy.maxEvents ~/ 2 &&
        _load.bytes <= policy.maxBytes ~/ 2) {
      link.isPaused = false;
      link.lastSeen = _clock.elapsed();
      link.subscription?.resume();
    }
  }

  /// Makes room, without ever losing an event that counts unnoticed.
  void _relieve() {
    _apply();
    if (_isEnded || _load.events == 0) return;
    final hubIsFull =
        hub._load.events > hub.maxEvents || hub._load.bytes > hub.maxBytes;
    if (!_isOverLimit && !hubIsFull) return;
    final link = _link;
    // Waiting for a missing event is no use if it cannot arrive anymore.
    final canWait = _phase != _Phase.following || _held.isEmpty;
    if (topic.source.canPause && canWait && link != null && !hubIsFull) {
      if (!link.isPaused) {
        link.isPaused = true;
        link.subscription?.pause();
      }
      return;
    }
    _overflows++;
    _held.clear();
    _lostHeld = true;
    if (!_pending.isEmpty) {
      _pending.clear();
      _received = _handedOver;
    }
    if (_phase == _Phase.following) {
      if (_unhealthySince == null) {
        _markUnhealthy();
        _gaps++;
        _emit(DataEventKind.liveGap);
      }
      _recover();
    }
  }

  // Applying and publishing

  /// Plans the next time to apply events and tell the listeners.
  void _changed() {
    if (_tickTimer != null || _isEnded) return;
    final last = _lastTick;
    final wait = last == null
        ? Duration.zero
        : last + policy.publishInterval - _clock.elapsed();
    _tickTimer = _clock.schedule(wait.isNegative ? Duration.zero : wait, _tick);
  }

  void _tick() {
    _tickTimer = null;
    _lastTick = _clock.elapsed();
    _apply();
    if (_isEnded) return;
    _checkLimits();
    final state = _state;
    if (state._sameAs(_published)) return;
    _published = state;
    if (_listeners.isEmpty) return;
    _publishedCount++;
    for (final listener in _listeners.toList()) {
      listener.send(state);
    }
  }

  /// The last event that was handed over, even if that is not done yet.
  int? _handedOver;

  void _apply() {
    if (_pending.isEmpty || _isHandingOver || _isEnded) return;
    final delay = _clock.elapsed() - _waitingSince!;
    final events = List<LiveEvent<E>>.unmodifiable(_pending.take());
    final position = _received;
    if (_phase == _Phase.following && delay > _maxDelay) _maxDelay = delay;
    if (topic case LiveFeed<E>(:final onEvents)) {
      return _handOver(onEvents, events, position);
    }
    final value = _value;
    if (value is! Present<S>) return;
    try {
      _value = Present((topic as LiveView<S, E>).apply(value.value, events));
    } on Object catch (error) {
      return _onApplyFailed(DataFormatFailure(cause: error), _applied);
    }
    _revision++;
    _onApplied(events, position);
  }

  void _handOver(
    FutureOr<void> Function(LiveContext, List<LiveEvent<E>>) onEvents,
    List<LiveEvent<E>> events,
    int? position,
  ) {
    final link = _link;
    final before = _applied;
    _handedOver = position;
    _isHandingOver = true;
    final FutureOr<void> result;
    try {
      result = onEvents(LiveContext._(scope, _ended.signal), events);
    } on Object catch (error, stack) {
      _isHandingOver = false;
      return _onApplyFailed(_describe(error, stack), before);
    }
    if (result is! Future<void>) {
      _isHandingOver = false;
      return _onApplied(events, position);
    }
    result.then(
      (_) {
        _isHandingOver = false;
        if (_isEnded) return;
        _onApplied(events, position);
        _checkLimits();
        if (!_pending.isEmpty) _changed();
      },
      onError: (Object error, StackTrace stack) {
        _isHandingOver = false;
        if (_isEnded) return;
        _pending.clear();
        final failure = _describe(error, stack);
        if (identical(link, _link)) return _onApplyFailed(failure, before);
        // The next connection has to repeat them.
        _received = before;
        _failure = failure;
      },
    );
  }

  void _onApplied(List<LiveEvent<E>> events, int? position) {
    _appliedCount += events.length;
    _applied = position;
    _failedBatches = 0;
  }

  /// The events count as missing, because nobody knows how far they got.
  void _onApplyFailed(DataFailure failure, int? position) {
    if (_isEnded) return;
    _received = position;
    _markUnhealthy();
    if (_phase != _Phase.following) return;
    _held.clear();
    _stopRecovery();
    _attempts = ++_failedBatches;
    _onLoadFailed(failure);
  }

  void _emit(DataEventKind kind) => hub._link.emit(kind, label: topic.label);

  LiveStats _readStats() => LiveStats._(
    status: _status,
    listeners: _listeners.length,
    connections: _connections,
    received: _receivedCount,
    applied: _appliedCount,
    replaced: _replaced,
    duplicates: _duplicates,
    gaps: _gaps,
    loads: _loads,
    overflows: _overflows,
    published: _publishedCount,
    waitingEvents: _load.events,
    maxWaitingEvents: _load.maxEvents,
    maxWaitingBytes: _load.maxBytes,
    maxDelay: _maxDelay,
    lastRecovery: _lastRecovery,
  );
}

/// Keeps only the newest state for a listener that is paused.
final class _Listener<S> {
  _Listener(this.controller);

  final MultiStreamController<LiveState<S>> controller;
  LiveState<S>? held;
  LiveState<S>? _sent;

  void send(LiveState<S> state) {
    if (controller.isPaused) {
      held = state;
    } else {
      held = null;
      if (state._sameAs(_sent)) return;
      _sent = state;
      controller.add(state);
    }
  }

  void flush() {
    final state = held;
    held = null;
    if (state != null) send(state);
  }
}
