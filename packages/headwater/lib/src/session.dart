part of 'client.dart';

/// Work that belongs to a scope but not to a cached value.
abstract interface class _ScopedWork {
  /// Ends the work because its scope or client is going away.
  void detach(DataFailure reason);

  /// The running request, for diagnostics.
  List<Map<String, Object>> describe();
}

/// The data and work of one scope.
final class _Session {
  _Session(this.scope);

  final DataScope scope;
  final Map<QueryKey, _Entry<Object?>> entries = {};

  /// Uncached reads and writes.
  final Set<_ScopedWork> work = {};

  /// Batches that still accept items.
  final Map<QueryBatch<Object?, Object?>, _BatchRun<Object?>> batches = {};

  /// Writes by lane, in the order they were made. The first one is active.
  final Map<String, List<_MutationRun<Object?, Object?>>> lanes = {};

  /// The last save for each key with an owner. They run one after another, and
  /// never fail.
  final Map<QueryKey, Future<void>> saves = {};

  /// Keys the server denied. Their records are not shown until it allows them.
  final Set<QueryKey> denied = {};

  /// Changes to single queries by writes. They can outlive their entry.
  final Map<QueryKey, EditStack<Object?>> edits = {};

  /// How often the user was signed in again.
  int signIns = 0;
  Future<bool>? signingIn;
  bool _signInFailed = false;

  /// Asks the app to sign in again, once for everything that needs it.
  ///
  /// [signInsBefore] is the count when the denied request was sent. If it has
  /// changed since, the request only used old credentials.
  Future<bool> signInAgain(DataClient client, int signInsBefore) {
    if (signIns != signInsBefore) return Future.value(true);
    final handler = client.config.onUnauthenticated;
    if (handler == null || _signInFailed) return Future.value(false);
    return signingIn ??= _askApp(client, handler);
  }

  Future<bool> _askApp(
    DataClient client,
    Future<bool> Function(DataScope scope) handler,
  ) async {
    // Let the caller store this future first.
    await null;
    var signedIn = false;
    try {
      signedIn = await handler(scope);
    } on Object {
      // Handled like a refusal.
    }
    signingIn = null;
    signedIn ? signIns++ : _signInFailed = true;
    client._pumpAll();
    return signedIn;
  }

  /// Runs [action] after earlier saves for [key].
  Future<void> saveInOrder(QueryKey key, Future<void> Function() action) {
    final done = Completer<void>();
    final previous = saves[key] ?? Future.value();
    late final Future<void> last;
    last = done.future.then((_) {}, onError: (_) {}).then((_) {
      if (identical(saves[key], last)) saves.remove(key);
    });
    saves[key] = last;
    previous.then((_) async {
      try {
        await action();
        done.complete();
      } on Object catch (error, stack) {
        done.completeError(error, stack);
      }
    });
    return done.future;
  }

  void detachWork(DataFailure reason) {
    for (final item in work.toList()) {
      item.detach(reason);
    }
    work.clear();
    lanes.clear();
    batches.clear();
  }
}

/// A read with [ReadMode.noStore].
final class _PrivateRead<T> implements _ScopedWork {
  _PrivateRead(this.client, this.session, this.query, RequestPriority priority)
    : policy = query.policy ?? client.config.defaultPolicy {
    execution = _Execution<FetchResult<T>>(
      client: client,
      session: session,
      pool: client._reads,
      priority: priority,
      group: query.group,
      timeout: policy.timeout,
      retry: policy.retry,
      call: (execution) => query._loadChecked(
        QueryContext(
          scope: session.scope,
          cancelSignal: execution.signal,
          operationId: execution.operationId,
          attempt: execution.attempt,
          timeLeft: execution.timeLeft,
        ),
        () => false,
      ),
      onDone: (result) {
        _end(DataEventKind.fetchSucceeded);
        completer.complete((result as Fetched<T>).value);
      },
      onFailed: (failure, stack) {
        _end(DataEventKind.fetchFailed, failure.reason);
        completer.completeError(failure, stack);
      },
      onAttempt: (waited) => _emit(DataEventKind.fetchSent, duration: waited),
      onRetry: (failure) =>
          _emit(DataEventKind.fetchRetryScheduled, reason: failure.reason),
      onLate: () => _emit(DataEventKind.lateResultDiscarded),
    );
    session.work.add(this);
    _emit(DataEventKind.fetchStarted, cause: DataCause.uncached);
    execution.start();
  }

  final DataClient client;
  final _Session session;
  final DataQuery<T> query;
  final QueryPolicy policy;
  final Completer<T> completer = Completer<T>();
  late final _Execution<FetchResult<T>> execution;

  void cancel() => detach(const CancelledFailure());

  @override
  List<Map<String, Object>> describe() => [
    {'kind': 'read', ...execution.describe(query.label)},
  ];

  @override
  void detach(DataFailure reason) {
    if (completer.isCompleted) return;
    execution.cancel();
    _end(DataEventKind.fetchCancelled);
    completer.completeError(reason, StackTrace.current);
  }

  void _emit(
    DataEventKind kind, {
    DataCause? cause,
    Duration? duration,
    String? reason,
  }) => client._emit(
    kind,
    query.label,
    run: execution,
    cause: cause,
    duration: duration,
    reason: reason,
  );

  void _end(DataEventKind kind, [String? reason]) {
    session.work.remove(this);
    _emit(
      kind,
      duration: client._clock.elapsed() - execution.startedAt,
      reason: reason,
    );
  }
}
