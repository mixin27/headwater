part of 'client.dart';

/// What reading the records gave: a value, or an error.
typedef _OwnerRead<T> = (DataValue<T>? value, Object? error);

/// The current request of an entry.
final class _Job<T> {
  late final _Execution<FetchResult<T>> execution;

  /// When the fetcher was last called.
  int calledAt = 0;

  /// Keeps running without listeners, for a refresh behind a stale value.
  bool background = false;

  /// Whether it replaced a request that was out of date.
  bool isReplacement = false;

  /// When its result went out of date, if it may still finish.
  int? outdatedAt;
}

/// A one-shot read that waits for the entry's request.
final class _Waiter<T> {
  _Waiter(this.priority, this.mode, this.since, {required this.allowsFallback});

  final Completer<T> completer = Completer<T>();

  /// When it asked, on the client's own count.
  final int since;

  final RequestPriority priority;

  /// Which value it accepts, if one is found on disk.
  final ReadMode mode;

  /// Whether it was answered with a value from disk.
  bool fromCache = false;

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
      tags = query.tags ?? const {},
      codec = query.codec,
      owner = query.owner {
    final shape = query.entities;
    if (shape != null) {
      shared = client._entities.bind(session.scope, shape, _onShared);
    }
  }

  final DataClient client;
  final _Session session;
  DataQuery<T> query;
  QueryPolicy policy;
  Set<String> tags;
  ValueCodec<T>? codec;
  final RecordOwner<T>? owner;

  /// Holds the records of [value], if they are shared with other queries.
  EntityBinding<T>? shared;

  /// How long changes are collected before they are saved.
  static const _saveDelay = Duration(seconds: 1);

  /// Saves the value again after records or edits changed it.
  Timer? _saveTimer;

  /// Whether the last request was sent to clear up the one before it.
  bool _isReconciling = false;

  /// The accepted value. See [shown].
  DataValue<T> value = Absent<T>();
  Duration _validatedElapsed = Duration.zero;
  DateTime _validatedWall = DateTime.utc(0);
  bool invalidated = false;

  /// Whether it is known when the source confirmed the value.
  bool _confirmed = false;
  DataFailure? failure;
  int revision = 0;
  ResponseInfo info = const ResponseInfo();

  /// How often the source sent or confirmed a value.
  int confirmations = 0;

  _Job<T>? job;

  /// Set while the value is read from disk. No request starts meanwhile. Like
  /// [job], it is replaced or cleared to ignore a late result.
  Object? _restoring;
  StreamSubscription<void>? _ownerChanges;

  /// Shown while there are no records, if the source confirmed that.
  DataValue<T> _whenEmpty = Absent<T>();
  Future<void> _ownerReads = Future.value();
  Future<_OwnerRead<T>>? _nextOwnerRead;

  final Set<_Waiter<T>> waiters = {};
  final Set<_Watcher<T>> watchers = {};

  /// For the next change in freshness, or the end of retention.
  Timer? _timer;
  Timer? _pollTimer;
  Timer? _reconnectTimer;
  Duration? _lastFinished;
  Duration? _unusedSince;

  /// Names this entry in diagnostics.
  late final int id = ++client._entryIds;

  /// How often it was asked for. Halved when it is spared from removal.
  int uses = 0;

  /// Where the value came from, for diagnostics.
  String? _source;

  Type get type => T;

  void _emit(
    DataEventKind kind, {
    _Execution<Object?>? run,
    DataCause? cause,
    Duration? duration,
    String? reason,
  }) => client._emit(
    kind,
    query.label,
    query: id,
    run: run,
    cause: cause,
    duration: duration,
    reason: reason,
  );

  Map<String, Object> describe({required bool isParked}) {
    final freshness = _freshness(policy);
    return {
      'query': id,
      'label': ?query.label,
      'type': '$T',
      'freshness': freshness.name,
      'state': isRestoring
          ? 'reading disk'
          : job != null
          ? 'loading'
          : isParked
          ? 'other user'
          : watchers.isNotEmpty
          ? 'watched'
          : 'unused',
      if (freshness != Freshness.none) ...{
        'source': ?_source,
        if (_confirmed) 'ageMs': _age.inMilliseconds,
      },
      'watchers': watchers.length,
      'reads': waiters.length,
      'uses': uses,
      'edits': {...?_edits?.pending, ...?shared?.pendingWrites}.length,
      'problem': ?failure?.reason,
    };
  }

  bool get _removed => !identical(session.entries[query.key], this);

  /// The value's age. Devices can stop the monotonic clock while they sleep and
  /// can move the wall clock back, so the larger of the two is used.
  Duration get _age {
    final elapsed = client._clock.elapsed() - _validatedElapsed;
    final wall = client._clock.nowUtc().difference(_validatedWall);
    return wall > elapsed ? wall : elapsed;
  }

  bool get isRestoring => _restoring != null;

  EditStack<T>? get _edits => session.edits[query.key] as EditStack<T>?;

  /// The value with the changes of unanswered writes.
  DataValue<T> get shown {
    final edits = _edits;
    return edits == null ? value : edits.apply(value);
  }

  /// Saves a value that changed without a load.
  void _saveSoon() {
    final disk = client._disk;
    if (_saveTimer != null || disk == null) return;
    if (codec == null || owner != null) return;
    // Counts even if the app stops before the new value is saved.
    disk.invalidate(session.scope, KeySelection(query.key));
    _saveTimer = client._schedule(_saveDelay, _saveChanges);
  }

  void _saveChanges() {
    if (_saveTimer == null) return;
    _store();
    // Other copies on disk can hold older versions of the same records. So the
    // value is loaded again after a restart instead of trusting its age.
    client._disk?.invalidate(session.scope, KeySelection(query.key));
  }

  void _stopSaving() {
    _saveTimer?.cancel();
    _saveTimer = null;
  }

  void _drop() {
    _stopSaving();
    value = Absent<T>();
    shared?.clear();
  }

  /// Called when another query or a write changed one of the shared records.
  void _onShared({required bool reload}) {
    if (_removed || isRestoring) return;
    _saveSoon();
    final next = shared!.value;
    if (next != value) {
      value = next;
      revision = ++client._revision;
    }
    if (reload) return invalidate(dropValue: false);
    _settle();
    _publish();
  }

  /// Shows edits that were added, answered or taken back.
  void editsChanged() {
    final edits = _edits;
    // A shared value is put together from its records, so changes to the whole
    // stay on top until it is loaded again.
    if (edits != null && shared == null) {
      final folded = edits.fold(value);
      if (folded != value) {
        value = folded;
        _saveSoon();
      }
    }
    if (edits != null && edits.isEmpty) session.edits.remove(query.key);
    if (!isRestoring) _publish();
  }

  /// Changes the accepted value to what the server answered to a write.
  void commit(String operationId, T Function(T value) update) {
    final current = value;
    if (current is! Present<T>) return invalidate(dropValue: false);
    if (shared == null) {
      try {
        value = Present(update(current.value));
      } on Object {
        return invalidate(dropValue: false);
      }
      revision = ++client._revision;
      _store();
    } else {
      (session.edits[query.key] ??= EditStack<T>()) as EditStack<T>
        ..add(operationId, QueryEdit._lift(update))
        ..settle(operationId, confirmed: true, at: ++client._now);
      _saveSoon();
    }
    // A request that is running may have read the value before the write.
    final running = job;
    if (running != null && running.execution.called) {
      _abandonJob();
      if (isNeeded) {
        return _startJob(running.execution.priority, DataCause.invalidated);
      }
    }
    _settle();
    _publish();
  }

  void use(DataQuery<T> latest) {
    if ((latest.owner == null) != (owner == null)) {
      throw const ConfigurationFailure(
        'Queries with the same key must all have an owner, or none of them.',
      );
    }
    if ((latest.entities == null) != (shared == null)) {
      throw const ConfigurationFailure(
        'Queries with the same key must all have entities, or none of them.',
      );
    }
    query = latest;
    policy = latest.policy ?? policy;
    tags = latest.tags ?? tags;
    codec = latest.codec ?? codec;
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
    if (!_confirmed) return Freshness.stale;
    final age = _age;
    if (owner == null && age >= policy.maxAge) return Freshness.none;
    return invalidated || age >= _staleTime(policy)
        ? Freshness.stale
        : Freshness.fresh;
  }

  DataSnapshot<T> snapshot([QueryPolicy? readerPolicy]) {
    final freshness = _freshness(readerPolicy ?? policy);
    final usable = freshness != Freshness.none;
    return DataSnapshot(
      value: usable ? shown : Absent<T>(),
      freshness: freshness,
      activity: job == null && !isRestoring
          ? FetchActivity.idle
          : FetchActivity.fetching,
      failure: failure,
      validatedAt: usable && _confirmed ? _validatedWall : null,
      revision: usable ? revision : 0,
      pendingWrites: {...?_edits?.pending, ...?shared?.pendingWrites}.length,
    );
  }

  /// Returns a cached value that [mode] accepts now, or [Absent] if the read
  /// has to wait for a request.
  DataValue<T> readCached(ReadMode mode) {
    _dropExpired();
    final current = shown;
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
    _emit(DataEventKind.cacheHit);
    if (mode == ReadMode.cacheAndNetwork ||
        mode == ReadMode.staleWhileRevalidate && !isFresh) {
      ensureJob(RequestPriority.background, _causeOf(mode));
      job!.background = true;
    }
    _settle();
    return current;
  }

  /// Adds a read that waits for the next accepted value.
  _Waiter<T> addWaiter(
    RequestPriority priority, {
    ReadMode mode = ReadMode.networkOnly,
    bool allowsFallback = false,
    bool supersede = false,
  }) {
    final waiter = _Waiter<T>(
      priority,
      mode,
      ++client._now,
      allowsFallback: allowsFallback,
    );
    waiters.add(waiter);
    ensureJob(priority, _causeFor(priority, mode), supersede: supersede);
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
    if (mode == ReadMode.networkFirst || mode == ReadMode.networkOnly) {
      watcher.hiddenUntil = confirmations;
    }
    if (_needsRequest(mode)) {
      ensureJob(RequestPriority.visible, _causeOf(mode));
    }
    watchers.add(watcher);
    _settle();
    watcher.send(snapshot(), confirmations);
  }

  DataCause _causeFor(RequestPriority priority, ReadMode mode) =>
      priority == RequestPriority.prefetch
      ? DataCause.prefetch
      : _causeOf(mode);

  /// Why a read or listener with [mode] needs a request now.
  DataCause _causeOf(ReadMode mode) => switch (mode) {
    _ when _freshness(policy) == Freshness.none => DataCause.missing,
    ReadMode.networkFirst ||
    ReadMode.networkOnly ||
    ReadMode.cacheAndNetwork => DataCause.requested,
    _ => invalidated ? DataCause.invalidated : DataCause.stale,
  };

  bool _needsRequest(ReadMode mode) => switch (mode) {
    ReadMode.cacheOnly => false,
    ReadMode.cacheFirst ||
    ReadMode.staleWhileRevalidate => _freshness(policy) != Freshness.fresh,
    _ => true,
  };

  /// Looks for the value on disk. Reads that arrive meanwhile wait for it.
  void restore() {
    if (owner == null && (codec == null || client._disk == null)) return;
    final token = _restoring = Object();
    unawaited(owner == null ? _restoreCopy(token) : _restoreRecords(token));
  }

  Future<void> _restoreCopy(Object token) async {
    final disk = client._disk!;
    final codec = this.codec!;
    final stored = await disk.read(session.scope, query.key, query.label);
    if (!identical(_restoring, token)) return;
    DataValue<T> decoded = Absent<T>();
    if (stored != null) {
      try {
        if (stored.schema != codec.schema) {
          throw const FormatException('The stored value has another format.');
        }
        decoded = Present(codec.decode(stored.data, stored.version));
      } on Object {
        _emit(DataEventKind.storageFailed);
        if (!identical(_restoring, token)) return;
        disk.remove(session.scope, KeySelection(query.key));
      }
      if (!identical(_restoring, token)) return;
    }
    if (stored != null && decoded is Present<T>) {
      try {
        invalidated |=
            shared?.restore(decoded.value, stored.validatedAt) ?? false;
        decoded = shared?.value ?? decoded;
      } on Object {
        decoded = Absent<T>();
        disk.remove(session.scope, KeySelection(query.key));
      }
    }
    _restoring = null;
    if (stored != null && decoded is Present<T>) {
      final age = client._clock.nowUtc().difference(stored.validatedAt);
      value = decoded;
      info = stored.info;
      revision = ++client._revision;
      _confirmed = true;
      _validatedWall = stored.validatedAt;
      _validatedElapsed =
          client._clock.elapsed() - (age.isNegative ? Duration.zero : age);
      // A time in the future means that the clock was changed, so the real age
      // is unknown.
      invalidated = invalidated || stored.invalidated || age.isNegative;
      _source = 'disk';
      _emit(DataEventKind.restored);
      _dropExpired();
    }
    _proceed();
  }

  Future<void> _restoreRecords(Object token) async {
    // Give up control first, so the owner never runs inside a state change.
    await null;
    if (!identical(_restoring, token)) return;
    try {
      _ownerChanges = owner!
          .changes(session.scope)
          .listen((_) => _readOwner(), onError: (_) {});
    } on Object catch (error) {
      _onOwnerError(error);
    }
    await client._bounded(
      _readOwner(),
      onTimeout: () => (null, null),
      onError: (_) => (null, null),
    );
    if (!identical(_restoring, token)) return;
    _restoring = null;
    if (value is Present<T>) {
      _source = 'records';
      _emit(DataEventKind.restored);
    }
    _proceed();
  }

  /// Reads the records again and shows them. Reads run one after another, so an
  /// older state never replaces a newer one. The result never fails.
  Future<_OwnerRead<T>> _readOwner() {
    // One that has not started yet will see everything saved until now.
    final next = _nextOwnerRead;
    if (next != null) return next;
    final read = _ownerReads.then((_) async {
      _nextOwnerRead = null;
      if (_removed) return (null, null);
      try {
        final found = await owner!.read(session.scope);
        _showRecords(found);
        return (found, null);
      } on Object catch (error) {
        _onOwnerError(error);
        return (null, error);
      }
    });
    _nextOwnerRead = read;
    _ownerReads = read.then((_) {});
    return read;
  }

  void _showRecords(DataValue<T> found) {
    if (_removed) return;
    final next = session.denied.contains(query.key)
        ? Absent<T>()
        : found is Present<T>
        ? found
        : _whenEmpty;
    final recovered = failure is StorageFailure;
    if (recovered) failure = null;
    if (next == value && !recovered) return;
    if (next != value) {
      value = next;
      revision = ++client._revision;
    }
    if (isRestoring) return;
    _settle();
    _publish();
  }

  void _onOwnerError(Object error) {
    _emit(DataEventKind.storageFailed);
    if (_removed) return;
    failure = StorageFailure(cause: error);
    if (!isRestoring) _publish();
  }

  /// Answers everyone who waited for the disk, or starts a request for them.
  void _proceed() {
    for (final waiter in waiters.toList()) {
      try {
        final cached = readCached(waiter.mode);
        if (cached is Present<T>) {
          waiters.remove(waiter);
          waiter
            ..fromCache = true
            ..completer.complete(cached.value);
        } else {
          ensureJob(waiter.priority, _causeFor(waiter.priority, waiter.mode));
        }
      } on CacheMissFailure catch (failure, stack) {
        waiters.remove(waiter);
        waiter.completer.completeError(failure, stack);
      }
    }
    final waiting = watchers.where((watcher) => _needsRequest(watcher.mode));
    if (waiting.isNotEmpty) {
      ensureJob(RequestPriority.visible, _causeOf(waiting.first.mode));
    }
    _settle();
    _publish();
  }

  /// Joins the running request, or starts one. While the value is read from
  /// disk this does nothing, because [_proceed] decides afterwards.
  void ensureJob(
    RequestPriority priority,
    DataCause cause, {
    bool supersede = false,
  }) {
    if (isRestoring) return;
    final running = job;
    if (running != null) {
      if (!supersede || !running.execution.called) {
        _emit(DataEventKind.fetchJoined, run: running.execution);
        running.execution.promote(priority);
        return;
      }
      _abandonJob();
    }
    _startJob(priority, cause);
  }

  void _startJob(RequestPriority priority, DataCause cause) {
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
      call: (execution) {
        started
          ..calledAt = ++client._now
          ..outdatedAt = null;
        shared?.loadStarted();
        return batch != null
            ? _BatchRun.join(execution, batch, source._item)
            : _loadAndSave(execution, source);
      },
      onDone: (result) => _finish(started, () => _accept(started, result)),
      onFailed: (failure, stack) =>
          _finish(started, () => _reject(started, failure, stack)),
      onAttempt: (waited) => _emit(
        DataEventKind.fetchSent,
        run: started.execution,
        duration: waited,
      ),
      onRetry: (failure) => _emit(
        DataEventKind.fetchRetryScheduled,
        run: started.execution,
        reason: failure.reason,
      ),
      onLate: () => _emit(
        DataEventKind.lateResultDiscarded,
        run: started.execution,
        duration: _duration(started),
      ),
    );
    // Register before any asynchronous work, so other readers join this job.
    job = started;
    _emit(DataEventKind.fetchStarted, run: started.execution, cause: cause);
    started.execution.start();
    _settle();
    _publish();
  }

  /// Loads the value. With an owner, also saves it and reads it back.
  Future<FetchResult<T>> _loadAndSave(
    _Execution<FetchResult<T>> execution,
    DataQuery<T> source,
  ) async {
    final result = await source._loadChecked(
      _context(execution),
      () => value is Present<T>,
    );
    final owner = this.owner;
    // A result nobody waits for must not reach the records.
    if (owner == null || result is! Fetched<T> || execution.settled) {
      return result;
    }
    try {
      await session.saveInOrder(query.key, () async {
        if (!execution.settled) await owner.save(session.scope, result.value);
      });
    } on Object catch (error) {
      _emit(DataEventKind.storageFailed);
      throw StorageFailure(cause: error);
    }
    if (execution.settled) return result;
    session.denied.remove(query.key);
    final (saved, error) = await _readOwner();
    if (error != null) throw StorageFailure(cause: error);
    if (saved is Present<T>) {
      _whenEmpty = Absent<T>();
      return Fetched(saved.value, info: result.info);
    }
    // The source had nothing, for example an empty list.
    _whenEmpty = Present(result.value);
    return result;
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
    shared?.loadEnded();
    _settle();
    _publish();
  }

  void _accept(_Job<T> finished, FetchResult<T> result) {
    if (result is NotModified<T> && value is! Present<T>) {
      // The value expired just before this confirmation arrived.
      const failure = DataFormatFailure(cause: 'The confirmed value expired');
      return _reject(finished, failure, StackTrace.current);
    }
    var isUnsure = false;
    final shared = this.shared;
    if (shared != null) {
      try {
        isUnsure = shared.accept(switch (result) {
          Fetched(:final value) => value,
          NotModified() => (shared.accepted as Present<T>).value,
        });
      } on Object catch (error, stack) {
        return _reject(finished, DataFormatFailure(cause: error), stack);
      }
      value = shared.value;
      revision = ++client._revision;
    }
    switch (result) {
      case Fetched(value: final loaded, info: final received):
        info = received;
        // With an owner, the records were read already and are the truth.
        if (shared == null && (owner == null || value is! Present<T>)) {
          value = Present(loaded);
          revision = ++client._revision;
        }
      case NotModified(info: final received):
        info = received ?? info;
    }
    _validatedElapsed = client._clock.elapsed();
    _validatedWall = client._clock.nowUtc();
    invalidated = isUnsure;
    _confirmed = true;
    failure = null;
    confirmations++;
    _edits?.accept(finished.calledAt);
    editsChanged();
    _store();
    _source = 'network';
    _emit(
      DataEventKind.fetchSucceeded,
      run: finished.execution,
      duration: _duration(finished),
      reason: result is NotModified<T> ? 'notModified' : null,
    );
    final accepted = shown;
    final outdated = finished.outdatedAt;
    if (outdated != null) invalidated = true;
    for (final waiter in _takeWaiters()) {
      // It asked after the value went out of date, so it needs a newer one.
      if (outdated != null && waiter.since > outdated) {
        waiters.add(waiter);
        continue;
      }
      accepted is Present<T>
          ? waiter.completer.complete(accepted.value)
          // The record was removed while it was loading.
          : waiter.completer.completeError(
              const RejectedFailure(code: 'removed'),
              StackTrace.current,
            );
    }
    if (outdated != null) {
      _isReconciling = false;
      if (isNeeded) {
        _startJob(finished.execution.priority, DataCause.invalidated);
        job!.isReplacement = true;
      }
      return;
    }
    // Something changed the records meanwhile, so ask once more. If they keep
    // changing, the value stays stale instead of loading again and again.
    if (isUnsure && !_isReconciling && isNeeded) {
      _isReconciling = true;
      _startJob(RequestPriority.background, DataCause.recordsChanged);
    } else {
      _isReconciling = false;
    }
  }

  /// Saves the accepted value on disk, or removes one that may not be kept.
  void _store() {
    final disk = client._disk;
    final codec = this.codec;
    if (disk == null || codec == null || owner != null) return;
    final key = query.key;
    _stopSaving();
    var current = value;
    if (shared case final shared?) {
      current = shared.accepted;
      current = _edits?.applyConfirmed(current) ?? current;
    }
    if (!info.storable || current is! Present<T>) {
      return disk.remove(session.scope, KeySelection(key));
    }
    final accepted = current.value;
    final validatedAt = _validatedWall;
    final maxAge = policy.maxAge;
    final (info: savedInfo, tags: savedTags) = (info: info, tags: tags);
    disk.write(
      session.scope,
      key,
      query.label,
      () => StoredValue(
        data: codec.encode(accepted),
        schema: codec.schema,
        version: codec.version,
        validatedAt: validatedAt,
        expiresAt: validatedAt.add(maxAge),
        info: savedInfo,
        tags: savedTags,
      ),
    );
  }

  void _reject(_Job<T> finished, DataFailure reason, StackTrace stack) {
    failure = reason;
    // A user who lost access must not keep seeing the data.
    if (reason is AccessFailure) {
      _drop();
      if (owner == null) {
        client._disk?.remove(session.scope, KeySelection(query.key));
      } else {
        session.denied.add(query.key);
      }
    }
    _emit(
      DataEventKind.fetchFailed,
      run: finished.execution,
      duration: _duration(finished),
      reason: reason.reason,
    );
    final canFallBack =
        reason is TransportFailure &&
        !info.mustRevalidate &&
        _freshness(policy) != Freshness.none;
    for (final waiter in _takeWaiters()) {
      if (canFallBack && waiter.allowsFallback) {
        waiter.completer.complete((shown as Present<T>).value);
      } else {
        waiter.completer.completeError(reason, stack);
      }
    }
  }

  /// Marks the value out of date and replaces a request that may have read it.
  void invalidate({required bool dropValue}) {
    invalidated = true;
    final drop = dropValue && owner == null;
    if (drop) {
      _drop();
      failure = null;
    }
    if (isRestoring) {
      if (!drop) return;
      _restoring = null;
      return _proceed();
    }
    final running = job;
    if (!drop &&
        running != null &&
        running.execution.called &&
        running.isReplacement &&
        isNeeded) {
      // Replacing it again and again would never show anything new. So let it
      // finish, and load once more after that.
      running.outdatedAt ??= ++client._now;
      _publish();
      return;
    }
    if (running != null && (running.execution.called || !isNeeded)) {
      _abandonJob();
    }
    if (isNeeded && job == null) {
      _startJob(
        running?.execution.priority ??
            (watchers.isEmpty
                ? RequestPriority.normal
                : RequestPriority.visible),
        DataCause.invalidated,
      );
      job!.isReplacement = running != null;
    } else {
      _settle();
      _publish();
    }
  }

  /// Ends every use of this entry because its scope or client is going away.
  void detach(DataFailure reason, {required bool keepValue}) {
    if (keepValue || reason is ClosedFailure) _saveChanges();
    _restoring = null;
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
    // Records can change while nobody listens, so they are read again later.
    if (!keepValue || owner != null) _drop();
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
    shared?.loadEnded();
    _emit(
      DataEventKind.fetchCancelled,
      run: abandoned.execution,
      duration: _duration(abandoned),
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
      _drop();
      _emit(DataEventKind.expired);
    }
  }

  /// Reloads soon if watched data is out of date or failed to load.
  void reloadAfter(Duration delay) {
    job?.execution.retryNow();
    if (_reconnectTimer != null || !_wantsReload) return;
    _reconnectTimer = client._schedule(delay, () {
      _reconnectTimer = null;
      if (_wantsReload) {
        _startJob(RequestPriority.background, DataCause.reconnected);
      }
    });
  }

  bool get _wantsReload =>
      job == null &&
      !isRestoring &&
      watchers.any((watcher) => watcher.usesNetwork) &&
      (failure != null || _freshness(policy) != Freshness.fresh);

  /// Plans the next poll, counted from the end of the last request. Paused
  /// listeners do not poll.
  void _schedulePoll() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (job != null || isRestoring || failure is AccessFailure) return;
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
      if (job == null) _startJob(RequestPriority.background, DataCause.poll);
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
      final stale = invalidated || !_confirmed || age >= staleTime;
      if (stale && owner != null) return;
      _schedule((stale ? policy.maxAge : staleTime) - age);
      return;
    }
    if (job != null || waiters.isNotEmpty || isRestoring) {
      _unusedSince = null;
      return;
    }
    if (value is Absent<T>) {
      _remove();
      return;
    }
    _unusedSince = client._clock.elapsed();
    if (policy.retentionTime == Duration.zero || !info.storable) {
      _evict('notKept');
      return;
    }
    inactive.add(this);
    _scheduleRetention();
    client._limitInactive();
  }

  void _scheduleRetention() {
    final unused = client._clock.elapsed() - _unusedSince!;
    final retention = policy.retentionTime - unused;
    final expiry = policy.maxAge - _age;
    _schedule(owner != null || retention < expiry ? retention : expiry);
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
        _startJob(RequestPriority.visible, DataCause.expired);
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
      _evict('unused');
    } else {
      _scheduleRetention();
    }
  }

  void _evict(String reason) {
    _emit(DataEventKind.evicted, reason: reason);
    _remove();
  }

  void _remove() {
    _saveChanges();
    for (final timer in [_timer, _pollTimer, _reconnectTimer]) {
      timer?.cancel();
    }
    _timer = _pollTimer = _reconnectTimer = null;
    unawaited(_ownerChanges?.cancel());
    _ownerChanges = null;
    client._inactive.remove(this);
    session.entries.remove(query.key);
    shared?.close();
    final edits = _edits?..removeSettled();
    if (edits != null && edits.isEmpty) session.edits.remove(query.key);
    if (session.entries.isEmpty &&
        identical(client._parked[session.scope], session)) {
      client._parked.remove(session.scope);
    }
  }
}
