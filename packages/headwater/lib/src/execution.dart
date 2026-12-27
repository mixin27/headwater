part of 'client.dart';

/// The key under which a running fetcher finds its own [_Execution].
final Object _executionZoneKey = Object();

/// Runs one request: waits for its turn, retries, stops at its deadline and
/// signs in again if needed. Reports exactly one outcome, unless cancelled.
final class _Execution<R> {
  _Execution({
    required this.client,
    required this.session,
    required this.pool,
    required this.priority,
    required this.timeout,
    required this.retry,
    required this.call,
    required this.onDone,
    required this.onFailed,
    this.group,
    this.mayRetry,
    this.onAttemptFailed,
    this.onRetry,
    this.onAttempt,
    this.onLate,
    this.usesSlot = true,
    String? operationId,
  }) : operationId = operationId ?? client._newId() {
    final caller = Zone.current[_executionZoneKey];
    // Timers keep the zone of a request long after it ended.
    if (caller is _Execution<Object?> &&
        identical(caller.client, client) &&
        caller.sending &&
        !caller.settled) {
      parent = caller.trace;
    }
  }

  final DataClient client;
  final _Session session;
  final _Pool pool;
  final Duration timeout;
  final RetryPolicy retry;
  final String? group;
  final String operationId;

  /// Names this request in diagnostics.
  late final int trace = ++client._traces;

  /// The [trace] of the request whose function started this one.
  int? parent;

  Duration _submittedAt = Duration.zero;

  /// Whether it takes a place in [pool]. Batch members do not: their batch does.
  final bool usesSlot;

  final FutureOr<R> Function(_Execution<R> execution) call;
  final void Function(R result) onDone;
  final void Function(DataFailure failure, StackTrace stack) onFailed;
  final bool Function(SourceFailure failure)? mayRetry;
  final void Function(DataFailure failure)? onAttemptFailed;
  final void Function(SourceFailure failure)? onRetry;

  /// Told that the function is called, and how long that waited for its turn.
  final void Function(Duration waited)? onAttempt;
  final void Function()? onLate;

  /// Told about a higher priority, so a batch can follow its members.
  void Function(RequestPriority priority)? onPromoted;

  final CancelController _cancel = CancelController();
  final Zone _zone = Zone.current;

  RequestPriority priority;
  Duration startedAt = Duration.zero;
  int attempt = 0;
  int _tries = 0;
  bool _signedInAgain = false;
  bool settled = false;

  /// Whether the function was ever called. Before that nothing was read.
  bool called = false;

  /// Whether the function is running now.
  bool sending = false;

  /// Entries whose requests this one is waiting for.
  final List<_Entry<Object?>> waitingFor = [];

  _Ticket? _ticket;
  Timer? _deadline;
  Timer? _backoff;
  bool _serverAskedToWait = false;

  CancelSignal get signal => _cancel.signal;

  Duration get timeLeft => timeout - (client._clock.elapsed() - startedAt);

  /// What it does now, for diagnostics.
  String get state => sending
      ? waitingFor.isEmpty
            ? 'sent'
            : 'waiting for another request'
      : _backoff != null
      ? 'waiting to try again'
      : 'queued';

  Map<String, Object> describe(String? label) => {
    'trace': trace,
    'parent': ?parent,
    'label': ?label,
    'state': state,
    'priority': priority.name,
    'attempt': attempt,
    'ageMs': (client._clock.elapsed() - startedAt).inMilliseconds,
  };

  void start() {
    startedAt = client._clock.elapsed();
    _deadline = client._schedule(timeout, _onDeadline);
    _submit();
  }

  void promote(RequestPriority other) {
    if (other.index >= priority.index) return;
    priority = other;
    final ticket = _ticket;
    if (ticket != null) {
      ticket.priority = other;
      // It may no longer be held back by the background limit.
      pool.pump();
    }
    onPromoted?.call(other);
  }

  /// Skips the wait before a retry, unless the server asked for it.
  void retryNow() {
    if (_backoff == null || _serverAskedToWait) return;
    _backoff!.cancel();
    _backoff = null;
    _submit();
  }

  /// Stops without reporting an outcome.
  ///
  /// With [signalWork] false the running function is left alone and only its
  /// outcome is ignored.
  void cancel({bool signalWork = true}) {
    if (settled) return;
    _settle();
    if (signalWork) _cancel.cancel();
    _leavePool();
  }

  void _onDeadline() {
    if (settled) return;
    if (timeLeft > Duration.zero) {
      _deadline = client._schedule(timeLeft, _onDeadline);
      return;
    }
    const failure = TransportFailure(TransportProblem.timeout);
    if (sending) onAttemptFailed?.call(failure);
    _settle();
    _cancel.cancel();
    _leavePool();
    onFailed(failure, StackTrace.current);
  }

  void _settle() {
    settled = true;
    _deadline?.cancel();
    _backoff?.cancel();
    _backoff = null;
  }

  void _leavePool() {
    final ticket = _ticket;
    if (ticket != null) pool.releaseAfter(ticket, client.config.cancelGrace);
  }

  void _submit() {
    _submittedAt = client._clock.elapsed();
    if (!usesSlot) {
      unawaited(_attempt(null));
      return;
    }
    late final _Ticket ticket;
    ticket = _Ticket(
      priority: priority,
      group: group,
      since: startedAt,
      isBlocked: () => session.signingIn != null,
      onStart: () => unawaited(_attempt(ticket)),
      onRejected: () {
        if (!settled) _fail(const CapacityFailure(), StackTrace.current);
      },
    );
    _ticket = ticket;
    pool.submit(ticket);
  }

  Future<void> _attempt(_Ticket? ticket) async {
    // Give up control first, so user code never runs inside a state change.
    await null;
    void leave() {
      sending = false;
      if (ticket != null) pool.release(ticket);
      if (identical(_ticket, ticket)) _ticket = null;
    }

    if (settled) return leave();
    attempt++;
    _tries++;
    called = true;
    sending = true;
    onAttempt?.call(client._clock.elapsed() - _submittedAt);
    final sentAt = pool.sent++;
    final signIns = session.signIns;
    final R result;
    try {
      result = await _callInZone();
    } on Object catch (error, stack) {
      final failure = _describe(error, stack);
      if (usesSlot) pool.report(group, sentAt, failure);
      leave();
      if (settled) return onLate?.call();
      _onAttemptFailed(failure, stack, signIns);
      return;
    }
    if (usesSlot) pool.report(group, sentAt, null);
    leave();
    if (settled) return onLate?.call();
    _settle();
    onDone(result);
  }

  /// Runs [call] in the zone of whoever asked for this request.
  Future<R> _callInZone() {
    // Create the completer here: a future's error does not reach listeners in
    // another error zone.
    final completer = Completer<R>();
    _zone.fork(zoneValues: {_executionZoneKey: this}).run(() {
      _invoke().then(completer.complete, onError: completer.completeError);
    });
    return completer.future;
  }

  Future<R> _invoke() async => await call(this);

  static DataFailure _describe(Object error, StackTrace stack) =>
      switch (error) {
        SourceFailure() ||
        ConfigurationFailure() ||
        StorageFailure() ||
        CapacityFailure() => error as DataFailure,
        TimeoutException() => TransportFailure(
          TransportProblem.timeout,
          cause: error,
        ),
        _ => FetchFailure(error, stack),
      };

  void _onAttemptFailed(DataFailure failure, StackTrace stack, int signIns) {
    onAttemptFailed?.call(failure);
    if (failure is AccessFailure &&
        failure.problem == AccessProblem.unauthenticated &&
        !_signedInAgain) {
      _signedInAgain = true;
      _tries--;
      unawaited(
        session.signInAgain(client, signIns).then((signedIn) {
          if (settled) return;
          signedIn ? _submit() : _fail(failure, stack);
        }),
      );
      return;
    }
    if (failure is SourceFailure &&
        failure.canRetry &&
        _tries < retry.maxAttempts &&
        (mayRetry?.call(failure) ?? true)) {
      final asked = failure is TransportFailure ? failure.retryAfter : null;
      final delay = retry._delay(_tries, client._random, asked);
      if (delay < timeLeft) {
        _serverAskedToWait = asked != null;
        onRetry?.call(failure);
        _backoff = client._schedule(delay, () {
          _backoff = null;
          _submit();
        });
        return;
      }
    }
    _fail(failure, stack);
  }

  void _fail(DataFailure failure, StackTrace stack) {
    _settle();
    onFailed(failure, stack);
  }

  /// Waits for [read], which this request's own function started, without
  /// holding back other requests meanwhile.
  Future<T> waitFor<T>(_Entry<Object?> entry, Future<T> read) async {
    final ticket = _ticket;
    waitingFor.add(entry);
    if (waitingFor.length == 1 && ticket != null) pool.suspend(ticket);
    try {
      return await read;
    } finally {
      waitingFor.remove(entry);
      if (waitingFor.isEmpty && ticket != null && !settled) {
        await pool.resume(ticket);
      }
    }
  }

  /// Whether this request is waiting, directly or not, for [other].
  bool waitsFor(_Execution<Object?> other, [Set<Object>? seen]) {
    final visited = seen ?? {};
    if (!visited.add(this)) return false;
    for (final entry in waitingFor) {
      final next = entry.job?.execution;
      if (next == null) continue;
      if (identical(next, other) || next.waitsFor(other, visited)) return true;
    }
    return false;
  }
}
