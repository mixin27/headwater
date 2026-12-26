import 'dart:async';

import 'package:headwater_core/headwater_core.dart';

import 'query.dart';

part 'entry.dart';

/// Settings for a [DataClient].
final class ClientConfig {
  /// Creates settings.
  const ClientConfig({
    this.defaultPolicy = const QueryPolicy(),
    this.maxInactiveQueries = 256,
    this.clock,
    this.observers = const [],
  });

  /// The policy for queries that do not set one.
  final QueryPolicy defaultPolicy;

  /// How many unused values stay in memory. The least recently used value is
  /// removed first.
  final int maxInactiveQueries;

  /// The source of time. `null` uses a [SystemClock].
  final Clock? clock;

  /// Receive diagnostic events.
  final List<DataObserver> observers;
}

/// What a client is holding right now.
final class ClientStats {
  const ClientStats._(this.queries, this.requests, this.watchers, this.reads);

  /// Queries in memory, for every scope.
  final int queries;

  /// Requests that are running and still needed.
  final int requests;

  /// Active stream listeners.
  final int watchers;

  /// One-shot reads waiting for a request.
  final int reads;

  @override
  String toString() =>
      'ClientStats(queries: $queries, requests: $requests, '
      'watchers: $watchers, reads: $reads)';
}

/// A one-shot read that can be cancelled.
final class ReadHandle<T> {
  ReadHandle._(this.result, this._cancel);

  /// The value, or a [DataFailure].
  final Future<T> result;

  final void Function() _cancel;

  /// Stops waiting. [result] fails with a [CancelledFailure] unless it is
  /// already done. The request itself stops only if nobody else needs it.
  void cancel() => _cancel();
}

/// Loads, shares and caches data.
///
/// Create one client and keep it for the life of the app or command. Call
/// [changeScope] when the user signs in or out, and [close] when done.
final class DataClient {
  /// Creates a client that reads data for [scope].
  ///
  /// Throws a [ConfigurationFailure] if [config] is invalid.
  DataClient({
    DataScope scope = const DataScope(),
    this.config = const ClientConfig(),
  }) : _clock = config.clock ?? SystemClock(),
       _observers = [...config.observers],
       _session = _Session(scope) {
    config.defaultPolicy.validate();
    if (config.maxInactiveQueries < 0) {
      throw const ConfigurationFailure(
        'maxInactiveQueries must not be negative.',
      );
    }
  }

  /// The settings this client was created with.
  final ClientConfig config;

  final Clock _clock;
  final List<DataObserver> _observers;
  _Session _session;

  /// Scopes left with `purge: false`. Their entries expire like any other.
  final Map<DataScope, _Session> _parked = {};

  /// Unused entries, least recently used first.
  final Set<_Entry<Object?>> _inactive = {};
  int _revision = 0;
  Future<void>? _closing;

  /// The scope that reads currently use.
  DataScope get scope => _session.scope;

  /// Whether [close] was called.
  bool get isClosed => _closing != null;

  /// What the client is holding, for diagnostics and tests.
  ClientStats get stats {
    var queries = 0, requests = 0, watchers = 0, reads = 0;
    for (final session in [_session, ..._parked.values]) {
      for (final entry in session.entries.values) {
        queries++;
        if (entry.job != null) requests++;
        watchers += entry.watchers.length;
        reads += entry.waiters.length;
      }
    }
    return ClientStats._(queries, requests, watchers, reads);
  }

  /// Returns the value of [query].
  ///
  /// - A fresh value is returned without a request.
  /// - A stale value is returned at once and refreshed in the background. Use
  ///   [refresh] when you need the current value.
  /// - Otherwise this waits for a request, joining one that is running.
  ///
  /// Fails with a [DataFailure].
  Future<T> fetch<T>(DataQuery<T> query) {
    try {
      final entry = _open(query);
      final cached = entry.readForFetch();
      if (cached case Present(:final value)) return Future.value(value);
      return entry.addWaiter().future;
    } on DataFailure catch (failure, stack) {
      return Future.error(failure, stack);
    }
  }

  /// Like [fetch], without creating a [DataQuery] first.
  Future<T> fetchOnce<T>({
    required QueryKey key,
    required Fetcher<T> fetcher,
    QueryPolicy? policy,
    String? label,
  }) => fetch(
    DataQuery<T>(key: key, fetcher: fetcher, policy: policy, label: label),
  );

  /// Like [fetch], but the read can be cancelled.
  ReadHandle<T> start<T>(DataQuery<T> query) {
    try {
      final entry = _open(query);
      final cached = entry.readForFetch();
      if (cached case Present(:final value)) {
        return ReadHandle._(Future.value(value), () {});
      }
      final waiter = entry.addWaiter();
      // A caller that cancels often stops listening to the result.
      waiter.future.ignore();
      return ReadHandle._(waiter.future, () => entry.cancelWaiter(waiter));
    } on DataFailure catch (failure, stack) {
      final result = Future<T>.error(failure, stack)..ignore();
      return ReadHandle._(result, () {});
    }
  }

  /// Requests the current value of [query] and waits for it, even if a cached
  /// value is fresh.
  ///
  /// Joins a request that is already running. Set [supersede] to replace that
  /// request instead: its other callers then receive the new result too. A
  /// failed refresh keeps the cached value.
  Future<T> refresh<T>(DataQuery<T> query, {bool supersede = false}) {
    try {
      return _open(query).addWaiter(supersede: supersede).future;
    } on DataFailure catch (failure, stack) {
      return Future.error(failure, stack);
    }
  }

  /// Watches [query].
  ///
  /// Each listener first receives the current snapshot, then every change.
  /// Listening loads a missing value and refreshes a stale one. Failures arrive
  /// inside snapshots, so the stream continues after them.
  ///
  /// While a listener is paused it keeps only the newest snapshot. On
  /// [changeScope] listeners receive an empty snapshot with a
  /// [ScopeChangedFailure], and the stream ends. Listen again to load data for
  /// the new scope.
  Stream<DataSnapshot<T>> watch<T>(DataQuery<T> query) {
    _checkOpen();
    return Stream<DataSnapshot<T>>.multi((controller) {
      try {
        _open(query).addWatcher(controller);
      } on DataFailure catch (failure, stack) {
        controller
          ..addError(failure, stack)
          ..close();
      }
    });
  }

  /// Returns what is in memory for [query] without starting a request.
  DataSnapshot<T> peek<T>(DataQuery<T> query) {
    _checkOpen();
    query.policy?.validate();
    final entry = _session.entries[query.key];
    if (entry == null) return DataSnapshot<T>.empty();
    return _typed(entry, query).snapshot(query.policy);
  }

  /// Marks the value for [key] as out of date.
  ///
  /// A request that is running is replaced, because it may have read old data.
  /// Its callers receive the new result. Values being watched reload now, and
  /// others reload when next read. Set [exact] to `false` to include every key
  /// that starts with [key].
  void invalidate(QueryKey key, {bool exact = true}) {
    _checkOpen();
    for (final entry in _match(key, exact)) {
      entry.invalidate(dropValue: false);
    }
  }

  /// Removes the cached value for [key].
  ///
  /// Works like [invalidate], but the old value is no longer shown while a new
  /// one loads.
  void evict(QueryKey key, {bool exact = true}) {
    _checkOpen();
    for (final entry in _match(key, exact)) {
      entry.invalidate(dropValue: true);
    }
  }

  /// Switches to another user, tenant or access level.
  ///
  /// The switch takes effect before this method returns. Reads that are still
  /// waiting fail with a [ScopeChangedFailure], streams end, and results still
  /// on their way are ignored.
  ///
  /// With [purge], the old scope's values are removed from memory. Without it
  /// they stay for their retention time, so switching back is quick. They are
  /// not visible in the meantime.
  Future<void> changeScope(DataScope newScope, {bool purge = true}) {
    _checkOpen();
    final old = _session;
    // Install the new session first, so nothing below can reach the old one.
    if (newScope == old.scope) {
      _session = purge ? _Session(newScope) : old;
    } else {
      _session = _parked.remove(newScope) ?? _Session(newScope);
      if (!purge) _parked[old.scope] = old;
    }
    for (final entry in old.entries.values.toList()) {
      entry.detach(const ScopeChangedFailure(), keepValue: !purge);
    }
    if (old.entries.isEmpty && identical(_parked[old.scope], old)) {
      _parked.remove(old.scope);
    }
    return Future.value();
  }

  /// Adds an observer. It receives events until [removeObserver] is called.
  void addObserver(DataObserver observer) => _observers.add(observer);

  /// Removes an observer.
  void removeObserver(DataObserver observer) => _observers.remove(observer);

  /// Stops all work and removes all values. Repeated calls do nothing.
  ///
  /// Waiting reads fail with a [ClosedFailure] and streams end. Requests are
  /// told to cancel, and results that still arrive are ignored.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() {
    for (final session in [_session, ..._parked.values]) {
      for (final entry in session.entries.values.toList()) {
        entry.detach(const ClosedFailure(), keepValue: false);
      }
    }
    _parked.clear();
    return Future.value();
  }

  void _checkOpen() {
    if (isClosed) throw const ClosedFailure();
  }

  _Entry<T> _open<T>(DataQuery<T> query) {
    _checkOpen();
    query.policy?.validate();
    final existing = _session.entries[query.key];
    if (existing != null) return _typed(existing, query)..use(query);
    final entry = _Entry<T>(this, _session, query);
    _session.entries[query.key] = entry;
    return entry;
  }

  _Entry<T> _typed<T>(_Entry<Object?> entry, DataQuery<T> query) {
    // Generics are covariant, so `is` alone would accept a subtype.
    if (entry is _Entry<T> && entry.type == T) return entry;
    throw ConfigurationFailure(
      'Two queries share a key but have different types: ${entry.type} and '
      '$T. Use the same type, or different keys.',
    );
  }

  List<_Entry<Object?>> _match(QueryKey key, bool exact) {
    if (exact) return [?_session.entries[key]];
    return [
      for (final entry in _session.entries.values)
        if (entry.query.key.startsWith(key)) entry,
    ];
  }

  void _emit(DataEventKind kind, String? label, [Duration? duration]) {
    if (_observers.isEmpty) return;
    final event = DataEvent(
      kind: kind,
      timestamp: _clock.elapsed(),
      label: label,
      duration: duration,
    );
    // Deliver later, so an observer cannot interrupt a state change.
    scheduleMicrotask(() {
      for (final observer in _observers.toList()) {
        try {
          observer.onEvent(event);
        } on Object {
          // Diagnostics must not affect results.
        }
      }
    });
  }
}
