part of 'client.dart';

/// The current request of an entry.
final class _Job<T> {
  late final _Execution<FetchResult<T>> execution;

  /// Keeps running without listeners, for a refresh behind a stale value.
  bool background = false;
}

/// A one-shot read that waits for the entry's request.
final class _Waiter<T> {
  _Waiter({required this.allowsFallback});

  final Completer<T> completer = Completer<T>();

  /// Whether a usable cached value is acceptable if the server cannot be
  /// reached.
  final bool allowsFallback;
}

final class _Watcher<T> {
  _Watcher(this.controller, this.mode, this.pollInterval);

  final MultiStreamController<DataSnapshot<T>> controller;
  final ReadMode mode;
  final Duration? pollInterval;

  bool get usesNetwork => mode != ReadMode.cacheOnly;

  /// Hides values confirmed before this one started watching.
  int? hiddenUntil;
  DataSnapshot<T>? last;

  /// The newest snapshot that arrived while paused.
  DataSnapshot<T>? held;

  void send(DataSnapshot<T> current, int confirmations) {
    final snapshot = _view(current, confirmations);
    if (snapshot == last) {
      held = null;
      return;
    }
    if (controller.isPaused) {
      held = snapshot;
      return;
    }
    held = null;
    last = snapshot;
    controller.add(snapshot);
  }

  DataSnapshot<T> _view(DataSnapshot<T> current, int confirmations) {
    final limit = hiddenUntil;
    if (limit == null) return current;
    final fellBack =
        mode == ReadMode.networkFirst &&
        current.activity == FetchActivity.idle &&
        current.failure is TransportFailure;
    if (confirmations > limit || fellBack) {
      hiddenUntil = null;
      return current;
    }
    return DataSnapshot(
      value: Absent<T>(),
      freshness: Freshness.none,
      activity: current.activity,
      failure: current.failure,
    );
  }

  void flush() {
    final snapshot = held;
    if (snapshot == null) return;
    held = null;
    last = snapshot;
    controller.add(snapshot);
  }
}

/// The state of one key in one scope.
///
/// All changes happen synchronously here. A job may change the entry only while
/// it is still [job], which is what stops late results.
final class _Entry<T> {
  _Entry(this.client, this.session, this.query)
    : policy = query.policy ?? client.config.defaultPolicy,
      tags = query.tags ?? const {};

  final DataClient client;
  final _Session session;
  DataQuery<T> query;
  QueryPolicy policy;
  Set<String> tags;

  DataValue<T> value = Absent<T>();
  Duration _validatedElapsed = Duration.zero;
  DateTime _validatedWall = DateTime.utc(0);
  bool invalidated = false;
  DataFailure? failure;
  int revision = 0;
  ResponseInfo info = const ResponseInfo();

  /// How often the source sent or confirmed a value.
  int confirmations = 0;

  _Job<T>? job;
  final Set<_Waiter<T>> waiters = {};
  final Set<_Watcher<T>> watchers = {};

  /// For the next change in freshness, or the end of retention.
  Timer? _timer;
  Timer? _pollTimer;
  Timer? _reconnectTimer;
  Duration? _lastFinished;
  Duration? _unusedSince;

  Type get type => T;

  bool get _removed => !identical(session.entries[query.key], this);

  /// The value's age. Devices can stop the monotonic clock while they sleep and
  /// can move the wall clock back, so the larger of the two is used.
  Duration get _age {
    final elapsed = client._clock.elapsed() - _validatedElapsed;
    final wall = client._clock.nowUtc().difference(_validatedWall);
    return wall > elapsed ? wall : elapsed;
  }

  void use(DataQuery<T> latest) {
    query = latest;
    policy = latest.policy ?? policy;
    tags = latest.tags ?? tags;
  }

  /// Whether anything wants a value from the network.
  bool get isNeeded =>
      waiters.isNotEmpty || watchers.any((watcher) => watcher.usesNetwork);

  /// The policy's stale time, shortened if the server asked for that.
  Duration _staleTime(QueryPolicy policy) {
    final allowed = info.freshFor;
    return allowed != null && allowed < policy.staleTime
        ? allowed
        : policy.staleTime;
  }

  bool get isFresh => _freshness(policy) == Freshness.fresh;

  Freshness _freshness(QueryPolicy policy) {
    if (value is Absent<T>) return Freshness.none;
    final age = _age;
    if (age >= policy.maxAge) return Freshness.none;
    return invalidated || age >= _staleTime(policy)
        ? Freshness.stale
        : Freshness.fresh;
  }

  DataSnapshot<T> snapshot([QueryPolicy? readerPolicy]) {
    final freshness = _freshness(readerPolicy ?? policy);
    final usable = freshness != Freshness.none;
    return DataSnapshot(
      value: usable ? value : Absent<T>(),
      freshness: freshness,
      activity: job == null ? FetchActivity.idle : FetchActivity.fetching,
      failure: failure,
      validatedAt: usable ? _validatedWall : null,
      revision: usable ? revision : 0,
    );
  }

  /// Returns a cached value that [mode] accepts now, or [Absent] if the read
  /// has to wait for a request.
  DataValue<T> readCached(ReadMode mode) {
    _dropExpired();
    final current = value;
    final freshness = _freshness(policy);
    final isFresh = freshness == Freshness.fresh;
    final isUsable = isFresh || freshness == Freshness.stale;
    final isAccepted = switch (mode) {
      ReadMode.cacheOnly => isUsable,
      ReadMode.cacheFirst => isFresh,
      ReadMode.networkFirst ||
      ReadMode.networkOnly ||
      ReadMode.noStore => false,
      ReadMode.staleWhileRevalidate ||
      ReadMode.cacheAndNetwork => isFresh || isUsable && !info.mustRevalidate,
    };
    if (!isAccepted) {
      if (mode != ReadMode.cacheOnly) return Absent<T>();
      _settle();
      throw const CacheMissFailure();
    }
    client._emit(DataEventKind.cacheHit, query.label);
    if (mode == ReadMode.cacheAndNetwork ||
        mode == ReadMode.staleWhileRevalidate && !isFresh) {
      ensureJob(RequestPriority.background);
      job!.background = true;
    }
    _settle();
    return current;
  }

  /// Adds a read that waits for the next accepted value.
  _Waiter<T> addWaiter(
    RequestPriority priority, {
    bool allowsFallback = false,
    bool supersede = false,
  }) {
    final waiter = _Waiter<T>(allowsFallback: allowsFallback);
    waiters.add(waiter);
    ensureJob(priority, supersede: supersede);
    return waiter;
  }

  void cancelWaiter(_Waiter<T> waiter) {
    if (!waiters.remove(waiter)) return;
    waiter.completer.completeError(
      const CancelledFailure(),
      StackTrace.current,
    );
    _releaseInterest();
  }

  void addWatcher(
    MultiStreamController<DataSnapshot<T>> controller,
    ReadMode mode,
    Duration? pollInterval,
  ) {
    final watcher = _Watcher<T>(controller, mode, pollInterval);
    controller
      ..onPause = _schedulePoll
      ..onResume = () {
        watcher.flush();
        _schedulePoll();
      }
      ..onCancel = () {
        if (watchers.remove(watcher)) _releaseInterest();
      };
    _dropExpired();
    final needsRequest = switch (mode) {
      ReadMode.cacheOnly => false,
      ReadMode.cacheFirst ||
      ReadMode.staleWhileRevalidate => _freshness(policy) != Freshness.fresh,
      _ => true,
    };
    if (mode == ReadMode.networkFirst || mode == ReadMode.networkOnly) {
      watcher.hiddenUntil = confirmations;
    }
    if (needsRequest) ensureJob(RequestPriority.visible);
    watchers.add(watcher);
    _settle();
    watcher.send(snapshot(), confirmations);
  }

  /// Joins the running request, or starts one.
  void ensureJob(RequestPriority priority, {bool supersede = false}) {
    final running = job;
    if (running != null) {
      if (!supersede || !running.execution.called) {
        client._emit(DataEventKind.fetchJoined, query.label);
        running.execution.promote(priority);
        return;
      }
      _abandonJob();
    }
    _startJob(priority);
  }

  void _startJob(RequestPriority priority) {
    final started = _Job<T>();
    final source = query;
    final batch = source._batch;
    started.execution = _Execution<FetchResult<T>>(
      client: client,
      session: session,
      pool: client._reads,
      priority: priority,
      group: source.group,
      timeout: policy.timeout,
      retry: policy.retry,
      usesSlot: batch == null,
      call: (execution) => batch != null
          ? _BatchRun.join(execution, batch, source._item)
          : source._loadChecked(_context(execution), () => value is Present<T>),
      onDone: (result) => _finish(started, () => _accept(started, result)),
      onFailed: (failure, stack) =>
          _finish(started, () => _reject(started, failure, stack)),
      onRetry: () =>
          client._emit(DataEventKind.fetchRetryScheduled, source.label),
      onLate: () => client._emit(
        DataEventKind.lateResultDiscarded,
        source.label,
        _duration(started),
      ),
    );
    // Register before any asynchronous work, so other readers join this job.
    job = started;
    client._emit(DataEventKind.fetchStarted, source.label);
    started.execution.start();
    _settle();
    _publish();
  }

  QueryContext _context(_Execution<FetchResult<T>> execution) => QueryContext(
    scope: session.scope,
    cancelSignal: execution.signal,
    operationId: execution.operationId,
    attempt: execution.attempt,
    timeLeft: execution.timeLeft,
    validators: value is Present<T> && !(info.validators?.isEmpty ?? true)
        ? info.validators
        : null,
  );

  void _finish(_Job<T> finished, void Function() apply) {
    // The fence against late results. Replaced jobs are also cancelled, so this
    // should never happen, but correctness must not depend on that.
    if (!identical(job, finished)) return;
    job = null;
    _lastFinished = client._clock.elapsed();
    apply();
    _settle();
    _publish();
  }

  void _accept(_Job<T> finished, FetchResult<T> result) {
    if (result is NotModified<T> && value is! Present<T>) {
      // The value expired just before this confirmation arrived.
      const failure = DataFormatFailure(cause: 'The confirmed value expired');
      return _reject(finished, failure, StackTrace.current);
    }
    switch (result) {
      case Fetched(value: final loaded, info: final received):
        value = Present(loaded);
        info = received;
        revision = ++client._revision;
      case NotModified(info: final received):
        info = received ?? info;
    }
    _validatedElapsed = client._clock.elapsed();
    _validatedWall = client._clock.nowUtc();
    invalidated = false;
    failure = null;
    confirmations++;
    client._emit(
      DataEventKind.fetchSucceeded,
      query.label,
      _duration(finished),
    );
    final accepted = (value as Present<T>).value;
    for (final waiter in _takeWaiters()) {
      waiter.completer.complete(accepted);
    }
  }

  void _reject(_Job<T> finished, DataFailure reason, StackTrace stack) {
    failure = reason;
    // A user who lost access must not keep seeing the data.
    if (reason is AccessFailure) value = Absent<T>();
    client._emit(DataEventKind.fetchFailed, query.label, _duration(finished));
    final canFallBack =
        reason is TransportFailure &&
        !info.mustRevalidate &&
        _freshness(policy) != Freshness.none;
    for (final waiter in _takeWaiters()) {
      if (canFallBack && waiter.allowsFallback) {
        waiter.completer.complete((value as Present<T>).value);
      } else {
        waiter.completer.completeError(reason, stack);
      }
    }
  }

  /// Marks the value out of date and replaces a request that may have read it.
  void invalidate({required bool dropValue}) {
    invalidated = true;
    if (dropValue) {
      value = Absent<T>();
      failure = null;
    }
    final running = job;
    if (running != null && (running.execution.called || !isNeeded)) {
      _abandonJob();
    }
    if (isNeeded && job == null) {
      _startJob(
        running?.execution.priority ??
            (watchers.isEmpty
                ? RequestPriority.normal
                : RequestPriority.visible),
      );
    } else {
      _settle();
      _publish();
    }
  }

  /// Ends every use of this entry because its scope or client is going away.
  void detach(DataFailure reason, {required bool keepValue}) {
    if (job != null) _abandonJob();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    for (final waiter in _takeWaiters()) {
      waiter.completer.completeError(reason, StackTrace.current);
    }
    final ending = watchers.toList();
    watchers.clear();
    for (final watcher in ending) {
      watcher.held = null;
      if (reason is ScopeChangedFailure) {
        // Clears the old user's data from the screen.
        watcher.controller.add(DataSnapshot<T>.empty(failure: reason));
      }
      watcher.controller.close();
    }
    failure = null;
    if (!keepValue) value = Absent<T>();
    _settle();
  }

  List<_Waiter<T>> _takeWaiters() {
    final taken = waiters.toList();
    waiters.clear();
    return taken;
  }

  void _abandonJob() {
    final abandoned = job!;
    job = null;
    abandoned.execution.cancel();
    client._emit(
      DataEventKind.fetchCancelled,
      query.label,
      _duration(abandoned),
    );
  }

  Duration _duration(_Job<T> job) =>
      client._clock.elapsed() - job.execution.startedAt;

  void _releaseInterest() {
    final running = job;
    if (running != null && !running.background && !isNeeded) _abandonJob();
    _settle();
    _publish();
  }

  void _publish() {
    if (watchers.isEmpty) return;
    final current = snapshot();
    for (final watcher in watchers.toList()) {
      watcher.send(current, confirmations);
    }
  }

  void _dropExpired() {
    if (value is Present<T> && _freshness(policy) == Freshness.none) {
      value = Absent<T>();
      client._emit(DataEventKind.expired, query.label);
    }
  }

  /// Reloads soon if watched data is out of date or failed to load.
  void reloadAfter(Duration delay) {
    job?.execution.retryNow();
    if (_reconnectTimer != null || !_wantsReload) return;
    _reconnectTimer = client._schedule(delay, () {
      _reconnectTimer = null;
      if (_wantsReload) _startJob(RequestPriority.background);
    });
  }

  bool get _wantsReload =>
      job == null &&
      watchers.any((watcher) => watcher.usesNetwork) &&
      (failure != null || _freshness(policy) != Freshness.fresh);

  /// Plans the next poll, counted from the end of the last request. Paused
  /// listeners do not poll.
  void _schedulePoll() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (job != null || failure is AccessFailure) return;
    Duration? interval;
    for (final watcher in watchers) {
      final wanted = watcher.pollInterval;
      if (wanted == null || watcher.controller.isPaused) continue;
      if (interval == null || wanted < interval) interval = wanted;
    }
    if (interval == null) return;
    final now = client._clock.elapsed();
    final wait = (_lastFinished ??= now) + interval - now;
    _pollTimer = client._schedule(wait, () {
      _pollTimer = null;
      if (job == null) _startJob(RequestPriority.background);
    });
  }

  /// Updates polling, retention, eviction and the timer after a change.
  void _settle() {
    _schedulePoll();
    _timer?.cancel();
    _timer = null;
    if (_removed) return;
    final inactive = client._inactive;
    inactive.remove(this);

    if (watchers.isNotEmpty) {
      _unusedSince = null;
      if (value is Absent<T>) return;
      final age = _age;
      final staleTime = _staleTime(policy);
      final stale = invalidated || age >= staleTime;
      _schedule((stale ? policy.maxAge : staleTime) - age);
      return;
    }
    if (job != null || waiters.isNotEmpty) {
      _unusedSince = null;
      return;
    }
    if (value is Absent<T>) {
      _remove();
      return;
    }
    _unusedSince = client._clock.elapsed();
    if (policy.retentionTime == Duration.zero || !info.storable) {
      _evict();
      return;
    }
    inactive.add(this);
    _scheduleRetention();
    while (inactive.length > client.config.maxInactiveQueries) {
      inactive.first._evict();
    }
  }

  void _scheduleRetention() {
    final unused = client._clock.elapsed() - _unusedSince!;
    final retention = policy.retentionTime - unused;
    final expiry = policy.maxAge - _age;
    _schedule(retention < expiry ? retention : expiry);
  }

  void _schedule(Duration delay) {
    _timer = client._schedule(delay, _onTimer);
  }

  void _onTimer() {
    _timer = null;
    _dropExpired();
    if (watchers.isNotEmpty) {
      // A watcher must not be left without data once the value expires.
      if (value is Absent<T> && job == null && isNeeded) {
        _startJob(RequestPriority.visible);
      } else {
        _settle();
        _publish();
      }
      return;
    }
    final since = _unusedSince;
    if (since == null) return;
    if (value is Absent<T>) {
      _remove();
    } else if (client._clock.elapsed() - since >= policy.retentionTime) {
      _evict();
    } else {
      _scheduleRetention();
    }
  }

  void _evict() {
    client._emit(DataEventKind.evicted, query.label);
    _remove();
  }

  void _remove() {
    for (final timer in [_timer, _pollTimer, _reconnectTimer]) {
      timer?.cancel();
    }
    _timer = _pollTimer = _reconnectTimer = null;
    client._inactive.remove(this);
    session.entries.remove(query.key);
    if (session.entries.isEmpty &&
        identical(client._parked[session.scope], session)) {
      client._parked.remove(session.scope);
    }
  }
}
