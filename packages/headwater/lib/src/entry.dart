part of 'client.dart';

/// The data of one scope.
final class _Session {
  _Session(this.scope);

  final DataScope scope;
  final Map<QueryKey, _Entry<Object?>> entries = {};
}

/// One run of a fetcher.
final class _Job {
  _Job(this.startedAt);

  final Duration startedAt;
  final CancelController cancel = CancelController();

  /// Keeps running without listeners, for a refresh behind a stale value.
  bool background = false;

  /// Whether the fetcher was called. Before that it cannot hold old data.
  bool called = false;
}

final class _Watcher<T> {
  _Watcher(this.controller);

  final MultiStreamController<DataSnapshot<T>> controller;
  DataSnapshot<T>? last;

  /// The newest snapshot that arrived while paused.
  DataSnapshot<T>? held;

  void send(DataSnapshot<T> snapshot) {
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

  void flush() {
    final snapshot = held;
    if (snapshot != null) send(snapshot);
  }
}

/// The state of one key in one scope.
///
/// All changes happen synchronously here. A job may change the entry only while
/// it is still [job], which is what stops late results.
final class _Entry<T> {
  _Entry(this.client, this.session, this.query)
    : policy = query.policy ?? client.config.defaultPolicy;

  /// Browsers run timers longer than about 24 days immediately.
  static const Duration _maxTimer = Duration(days: 20);

  final DataClient client;
  final _Session session;
  DataQuery<T> query;
  QueryPolicy policy;

  DataValue<T> value = Absent<T>();
  Duration _validatedElapsed = Duration.zero;
  DateTime _validatedWall = DateTime.utc(0);
  bool invalidated = false;
  DataFailure? failure;
  int revision = 0;

  _Job? job;
  final Set<Completer<T>> waiters = {};
  final Set<_Watcher<T>> watchers = {};
  Timer? _timer;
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
  }

  Freshness _freshness(QueryPolicy policy) {
    if (value is Absent<T>) return Freshness.none;
    final age = _age;
    if (age >= policy.maxAge) return Freshness.none;
    return invalidated || age >= policy.staleTime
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

  /// Returns a usable value and starts a background refresh if it is stale.
  DataValue<T> readForFetch() {
    _dropExpired();
    final current = value;
    if (current is Present<T>) {
      client._emit(DataEventKind.cacheHit, query.label);
      if (_freshness(policy) == Freshness.stale) {
        ensureJob();
        job!.background = true;
      }
      _settle();
    }
    return current;
  }

  /// Adds a read that waits for the next accepted value.
  Completer<T> addWaiter({bool supersede = false}) {
    final waiter = Completer<T>();
    waiters.add(waiter);
    ensureJob(supersede: supersede);
    return waiter;
  }

  void cancelWaiter(Completer<T> waiter) {
    if (!waiters.remove(waiter)) return;
    waiter.completeError(const CancelledFailure(), StackTrace.current);
    _releaseInterest();
  }

  void addWatcher(MultiStreamController<DataSnapshot<T>> controller) {
    final watcher = _Watcher<T>(controller);
    controller
      ..onResume = watcher.flush
      ..onCancel = () {
        if (watchers.remove(watcher)) _releaseInterest();
      };
    _dropExpired();
    if (_freshness(policy) != Freshness.fresh) ensureJob();
    watchers.add(watcher);
    _settle();
    watcher.send(snapshot());
  }

  /// Joins the running request, or starts one.
  void ensureJob({bool supersede = false}) {
    final running = job;
    if (running != null) {
      if (!supersede || !running.called) {
        client._emit(DataEventKind.fetchJoined, query.label);
        return;
      }
      _abandonJob();
    }
    _startJob();
  }

  void _startJob() {
    final started = _Job(client._clock.elapsed());
    // Register before any asynchronous work, so other readers join this job.
    job = started;
    client._emit(DataEventKind.fetchStarted, query.label);
    unawaited(_run(started, query.fetcher));
    _settle();
    _publish();
  }

  Future<void> _run(_Job started, Fetcher<T> fetcher) async {
    // Give up control first, so a fetcher that uses the client never runs in
    // the middle of a state change.
    await null;
    if (!identical(job, started)) return;
    started.called = true;
    try {
      final result = await fetcher(
        QueryContext(scope: session.scope, cancelSignal: started.cancel.signal),
      );
      _finish(started, () => _accept(started, result));
    } on Object catch (error, stack) {
      _finish(started, () => _reject(started, FetchFailure(error, stack)));
    }
  }

  void _finish(_Job finished, void Function() apply) {
    if (!identical(job, finished)) {
      client._emit(
        DataEventKind.lateResultDiscarded,
        query.label,
        _duration(finished),
      );
      return;
    }
    job = null;
    apply();
    _settle();
    _publish();
  }

  void _accept(_Job finished, T result) {
    value = Present(result);
    _validatedElapsed = client._clock.elapsed();
    _validatedWall = client._clock.nowUtc();
    invalidated = false;
    failure = null;
    revision = ++client._revision;
    client._emit(
      DataEventKind.fetchSucceeded,
      query.label,
      _duration(finished),
    );
    for (final waiter in _takeWaiters()) {
      waiter.complete(result);
    }
  }

  void _reject(_Job finished, FetchFailure reason) {
    failure = reason;
    client._emit(DataEventKind.fetchFailed, query.label, _duration(finished));
    for (final waiter in _takeWaiters()) {
      waiter.completeError(reason, reason.causeStackTrace);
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
    final needed = waiters.isNotEmpty || watchers.isNotEmpty;
    if (running != null && (running.called || !needed)) _abandonJob();
    if (needed && job == null) {
      _startJob();
    } else {
      _settle();
      _publish();
    }
  }

  /// Ends every use of this entry because its scope or client is going away.
  void detach(DataFailure reason, {required bool keepValue}) {
    if (job != null) _abandonJob();
    for (final waiter in _takeWaiters()) {
      waiter.completeError(reason, StackTrace.current);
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

  List<Completer<T>> _takeWaiters() {
    final taken = waiters.toList();
    waiters.clear();
    return taken;
  }

  void _abandonJob() {
    final abandoned = job!;
    job = null;
    abandoned.cancel.cancel();
    client._emit(
      DataEventKind.fetchCancelled,
      query.label,
      _duration(abandoned),
    );
  }

  Duration _duration(_Job job) => client._clock.elapsed() - job.startedAt;

  void _releaseInterest() {
    final running = job;
    if (running != null &&
        !running.background &&
        waiters.isEmpty &&
        watchers.isEmpty) {
      _abandonJob();
    }
    _settle();
    _publish();
  }

  void _publish() {
    if (watchers.isEmpty) return;
    final current = snapshot();
    for (final watcher in watchers.toList()) {
      watcher.send(current);
    }
  }

  void _dropExpired() {
    if (value is Present<T> && _freshness(policy) == Freshness.none) {
      value = Absent<T>();
      client._emit(DataEventKind.expired, query.label);
    }
  }

  /// Updates retention, eviction and the timer after a change.
  void _settle() {
    _timer?.cancel();
    _timer = null;
    if (_removed) return;
    final inactive = client._inactive;
    inactive.remove(this);

    if (watchers.isNotEmpty) {
      _unusedSince = null;
      if (value is Absent<T>) return;
      final age = _age;
      final stale = invalidated || age >= policy.staleTime;
      _schedule((stale ? policy.maxAge : policy.staleTime) - age);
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
    if (policy.retentionTime == Duration.zero) {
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
    _timer = client._clock.schedule(
      delay > _maxTimer ? _maxTimer : delay,
      _onTimer,
    );
  }

  void _onTimer() {
    _timer = null;
    _dropExpired();
    if (watchers.isNotEmpty) {
      // A watcher must not be left without data once the value expires.
      if (value is Absent<T> && job == null) {
        _startJob();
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
    _timer?.cancel();
    _timer = null;
    client._inactive.remove(this);
    session.entries.remove(query.key);
    if (session.entries.isEmpty &&
        identical(client._parked[session.scope], session)) {
      client._parked.remove(session.scope);
    }
  }
}
