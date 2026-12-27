import 'dart:async';
import 'dart:math';

import 'package:headwater_core/headwater_core.dart';

part 'batch.dart';
part 'disk.dart';
part 'edit.dart';
part 'entry.dart';
part 'execution.dart';
part 'extension.dart';
part 'inspect.dart';
part 'mutation.dart';
part 'pages.dart';
part 'query.dart';
part 'scheduler.dart';
part 'session.dart';

/// Settings for a [DataClient].
final class ClientConfig {
  /// Creates settings.
  const ClientConfig({
    this.defaultPolicy = const QueryPolicy(),
    this.maxInactiveQueries = 256,
    this.eviction = EvictionPolicy.leastRecent,
    this.clock,
    this.observers = const [],
    this.maxConcurrentReads = 6,
    this.maxReadsPerGroup = 4,
    this.maxBackgroundReads = 2,
    this.adaptsToServer = false,
    this.maxConcurrentMutations = 4,
    this.maxWaiting = 256,
    this.cancelGrace = const Duration(seconds: 2),
    this.onUnauthenticated,
    this.store,
    this.storeTimeout = const Duration(seconds: 2),
    this.entities,
    this.random,
  });

  /// The policy for queries that do not set one.
  final QueryPolicy defaultPolicy;

  /// How many unused values stay in memory. See [eviction].
  final int maxInactiveQueries;

  /// Which unused value is removed first when there are too many.
  final EvictionPolicy eviction;

  /// The source of time. `null` uses a [SystemClock].
  final Clock? clock;

  /// Receive diagnostic events.
  final List<DataObserver> observers;

  /// How many read requests run at once.
  final int maxConcurrentReads;

  /// How many read requests run at once for one [DataQuery.group].
  final int maxReadsPerGroup;

  /// How many of the running reads may be prefetches or background refreshes.
  final int maxBackgroundReads;

  /// Whether to send fewer reads at once while the server says that there are
  /// too many.
  ///
  /// After a 429 or 503 response, the [DataQuery.group] of the request gets half
  /// as many places, and nothing is sent for it while the server asked to wait,
  /// for up to 30 seconds. Each success raises the limit again, up to
  /// [maxReadsPerGroup]. Use one group for each server.
  final bool adaptsToServer;

  /// How many writes are sent at once.
  final int maxConcurrentMutations;

  /// How many requests may wait for their turn, for reads and for writes. When
  /// there are more, a waiting prefetch is dropped, or else the new request
  /// fails with a [CapacityFailure].
  final int maxWaiting;

  /// How long a cancelled request keeps its place if it does not stop.
  final Duration cancelGrace;

  /// Called when the server says the user is not signed in.
  ///
  /// Sign in again, for example with a refresh token, and return whether it
  /// worked. If so, the request is sent once more. Requests in this scope wait
  /// meanwhile, so do not use the client in here. After a refusal it is not
  /// called again until [DataClient.changeScope].
  final Future<bool> Function(DataScope scope)? onUnauthenticated;

  /// Keeps values on disk. Only queries with a [DataQuery.codec] use it.
  ///
  /// The client does not close it. Close it after [DataClient.close].
  final CacheStore? store;

  /// How long a read waits for the disk before it uses the network instead.
  final Duration storeTimeout;

  /// Keeps the records that queries share, such as an `EntityStore` from the
  /// `headwater_entities` package. Create one for each client. The client
  /// closes it.
  final EntityHost? entities;

  /// Spreads out retries. Replace it in tests.
  final Random? random;

  void _validate() {
    defaultPolicy.validate();
    if (defaultPolicy.mode == ReadMode.noStore) {
      throw const ConfigurationFailure(
        'noStore cannot be the default. Use it for single reads.',
      );
    }
    if (maxInactiveQueries < 0 || maxWaiting < 0 || cancelGrace.isNegative) {
      throw const ConfigurationFailure(
        'maxInactiveQueries, maxWaiting and cancelGrace must not be negative.',
      );
    }
    if (maxConcurrentReads < 1 ||
        maxReadsPerGroup < 1 ||
        maxBackgroundReads < 1 ||
        maxConcurrentMutations < 1) {
      throw const ConfigurationFailure('Request limits must be at least 1.');
    }
    if (storeTimeout <= Duration.zero) {
      throw const ConfigurationFailure(
        'storeTimeout must be longer than zero.',
      );
    }
  }
}

/// Which unused value a client removes first.
enum EvictionPolicy {
  /// The one that was not used for the longest time.
  leastRecent,

  /// One that was rarely used, among those that were not used for long.
  ///
  /// Values that are opened again and again stay, even if someone scrolls
  /// through many others meanwhile. It removes more useful values than
  /// [leastRecent] if what is popular changes often.
  leastUsed,
}

/// What a client is holding right now.
final class ClientStats {
  const ClientStats._({
    required this.queries,
    required this.requests,
    required this.watchers,
    required this.reads,
    required this.mutations,
  });

  /// Queries in memory, for every scope.
  final int queries;

  /// Read requests that are still needed, including waiting ones.
  final int requests;

  /// Active stream listeners.
  final int watchers;

  /// One-shot reads waiting for a request.
  final int reads;

  /// Writes that are not done.
  final int mutations;

  @override
  String toString() =>
      'ClientStats(queries: $queries, requests: $requests, '
      'watchers: $watchers, reads: $reads, mutations: $mutations)';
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

/// How a prefetch ended.
enum PrefetchOutcome {
  /// The value was already fresh.
  alreadyFresh,

  /// The value was loaded.
  loaded,

  /// Loading failed.
  failed,

  /// There was too much other work.
  dropped,

  /// It was cancelled, or its scope or client went away.
  cancelled,
}

/// Follows one prefetch.
final class PrefetchHandle {
  PrefetchHandle._(this.outcome, this._cancel);

  /// How the prefetch ended. This future never fails.
  final Future<PrefetchOutcome> outcome;

  final void Function() _cancel;

  /// Stops the prefetch, unless something else now needs its result.
  void cancel() => _cancel();
}

/// Loads, shares and caches data, and sends writes.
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
       _random = config.random ?? Random(),
       _session = _Session(scope) {
    config._validate();
    config.entities?.open(scope);
  }

  /// The settings this client was created with.
  final ClientConfig config;

  final Clock _clock;
  final List<DataObserver> _observers;
  final Random _random;
  final Random _idSource = _secureRandom();
  late final _Disk? _disk = switch (config.store) {
    null => null,
    final store => _Disk(this, store),
  };
  _Session _session;

  late final _Pool _reads = _Pool(
    _clock,
    total: config.maxConcurrentReads,
    perGroup: config.maxReadsPerGroup,
    background: config.maxBackgroundReads,
    maxWaiting: config.maxWaiting,
    adapts: config.adaptsToServer,
    onLimit: (limit) => _emit(DataEventKind.limitChanged, null, count: limit),
  );
  late final _Pool _writes = _Pool(
    _clock,
    total: config.maxConcurrentMutations,
    perGroup: config.maxConcurrentMutations,
    background: config.maxConcurrentMutations,
    maxWaiting: config.maxWaiting,
  );

  /// Scopes left with `purge: false`. Their entries expire like any other.
  final Map<DataScope, _Session> _parked = {};

  /// Unused entries, least recently used first.
  final Set<_Entry<Object?>> _inactive = {};
  int _revision = 0;
  final Set<ClientLink> _links = {};

  /// Counts requests and answered writes, to tell which came first.
  int _now = 0;

  /// Number requests and entries in diagnostics.
  int _traces = 0;
  int _entryIds = 0;
  Future<void>? _closing;

  /// The scope that reads currently use.
  DataScope get scope => _session.scope;

  /// Whether [close] was called.
  bool get isClosed => _closing != null;

  /// What the client is holding, for diagnostics and tests.
  ClientStats get stats {
    var queries = 0, requests = 0, watchers = 0, reads = 0, mutations = 0;
    for (final session in [_session, ..._parked.values]) {
      for (final entry in session.entries.values) {
        queries++;
        if (entry.job != null) requests++;
        watchers += entry.watchers.length;
        reads += entry.waiters.length;
      }
      for (final item in session.work) {
        if (item is _PrivateRead) {
          requests++;
          reads++;
        } else {
          mutations++;
        }
      }
    }
    return ClientStats._(
      queries: queries,
      requests: requests,
      watchers: watchers,
      reads: reads,
      mutations: mutations,
    );
  }

  /// Describes everything the client holds, for tools that show it.
  ///
  /// It includes the parts that are connected to this client, such as live
  /// topics. It never holds keys, scopes or values.
  Future<List<Inspection>> inspect() => _inspect(this);

  /// Removes all unused values from memory, because the device needs it.
  ///
  /// Values that someone watches or waits for stay. Removed ones load again
  /// from the store or the network when they are needed.
  void releaseMemory() {
    for (final entry in _inactive.toList()) {
      entry._evict('memory');
    }
  }

  void _limitInactive() {
    var spared = 0;
    while (_inactive.length > config.maxInactiveQueries) {
      final oldest = _inactive.first;
      // Popular values get another round, with half of their count. The limit
      // keeps this quick.
      if (config.eviction == EvictionPolicy.leastUsed &&
          oldest.uses > 1 &&
          spared < 16) {
        spared++;
        oldest.uses ~/= 2;
        _inactive
          ..remove(oldest)
          ..add(oldest);
        continue;
      }
      oldest._evict('full');
    }
  }

  /// Returns the value of [query].
  ///
  /// By default a fresh value is returned without a request, and a stale one is
  /// returned at once and refreshed in the background. Use [refresh] when you
  /// need the current value. A missing value is loaded, joining a request that
  /// is already running.
  ///
  /// [mode] replaces the policy's mode for this read only.
  ///
  /// Fails with a [DataFailure].
  Future<T> fetch<T>(
    DataQuery<T> query, {
    ReadMode? mode,
    RequestPriority priority = RequestPriority.normal,
  }) {
    try {
      return query._withType(<X>(query) => _read(query, mode, priority).$1)
          as Future<T>;
    } on DataFailure catch (failure, stack) {
      return Future.error(failure, stack);
    }
  }

  /// Like [fetch], without creating a [DataQuery] first.
  Future<T> fetchOnce<T>({
    required QueryKey key,
    required Fetcher<T> fetcher,
    ReadMode? mode,
    QueryPolicy? policy,
    Set<String>? tags,
    ValueCodec<T>? codec,
    String? label,
  }) => fetch(
    DataQuery<T>(
      key: key,
      fetcher: fetcher,
      policy: policy,
      tags: tags,
      codec: codec,
      label: label,
    ),
    mode: mode,
  );

  /// Like [fetch], but the read can be cancelled.
  ReadHandle<T> start<T>(
    DataQuery<T> query, {
    ReadMode? mode,
    RequestPriority priority = RequestPriority.normal,
  }) =>
      query._withType(<X>(query) => _start(query, mode, priority))
          as ReadHandle<T>;

  ReadHandle<T> _start<T>(
    DataQuery<T> query,
    ReadMode? mode,
    RequestPriority priority,
  ) {
    try {
      final (result, cancel) = _read(query, mode, priority);
      // A caller that cancels often stops listening to the result.
      result.ignore();
      return ReadHandle._(result, cancel);
    } on DataFailure catch (failure, stack) {
      final result = Future<T>.error(failure, stack)..ignore();
      return ReadHandle._(result, () {});
    }
  }

  /// Loads [query] ahead of time if it is not fresh.
  ///
  /// It runs after other reads. A read that needs the same value joins it and
  /// raises its priority.
  PrefetchHandle prefetch<T>(DataQuery<T> query) =>
      query._withType(_startPrefetch);

  PrefetchHandle _startPrefetch<T>(DataQuery<T> query) {
    if (_modeOf(query, null) == ReadMode.noStore) {
      throw const ConfigurationFailure('A noStore query cannot be prefetched.');
    }
    final entry = _open(query);
    if (entry.isFresh) {
      entry._settle();
      return PrefetchHandle._(
        Future.value(PrefetchOutcome.alreadyFresh),
        () {},
      );
    }
    final waiter = entry.addWaiter(
      RequestPriority.prefetch,
      mode: ReadMode.cacheFirst,
    );
    return PrefetchHandle._(
      waiter.completer.future.then(
        (_) => waiter.fromCache
            ? PrefetchOutcome.alreadyFresh
            : PrefetchOutcome.loaded,
        onError: (Object failure) => switch (failure) {
          CapacityFailure() => PrefetchOutcome.dropped,
          CancelledFailure() ||
          ScopeChangedFailure() ||
          ClosedFailure() => PrefetchOutcome.cancelled,
          _ => PrefetchOutcome.failed,
        },
      ),
      () => entry.cancelWaiter(waiter),
    );
  }

  /// Requests the current value of [query] and waits for it, even if a cached
  /// value is fresh.
  ///
  /// Joins a request that is already running. Set [supersede] to replace that
  /// request instead: its other callers then receive the new result too. A
  /// failed refresh keeps the cached value.
  Future<T> refresh<T>(
    DataQuery<T> query, {
    bool supersede = false,
    RequestPriority priority = RequestPriority.critical,
  }) {
    try {
      if (_modeOf(query, null) == ReadMode.noStore) {
        throw const ConfigurationFailure(
          'A noStore query cannot be refreshed. Use fetch.',
        );
      }
      return query._withType(
            <X>(query) =>
                _wait(_open(query), priority, supersede: supersede).$1,
          )
          as Future<T>;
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
  ///
  /// [mode] replaces the policy's mode for these listeners. Set [pollInterval],
  /// of at least a second, to reload that long after each request ends. Polling
  /// stops while the listener is paused and after an [AccessFailure].
  Stream<DataSnapshot<T>> watch<T>(
    DataQuery<T> query, {
    ReadMode? mode,
    Duration? pollInterval,
  }) =>
      query._withType(<X>(query) => _watch(query, mode, pollInterval))
          as Stream<DataSnapshot<T>>;

  Stream<DataSnapshot<T>> _watch<T>(
    DataQuery<T> query,
    ReadMode? mode,
    Duration? pollInterval,
  ) {
    _checkOpen();
    if (pollInterval != null && pollInterval < const Duration(seconds: 1)) {
      throw const ConfigurationFailure(
        'pollInterval must be at least a second.',
      );
    }
    return Stream<DataSnapshot<T>>.multi((controller) {
      try {
        _checkOpen();
        final chosen = _modeOf(query, mode);
        if (chosen == ReadMode.noStore) {
          throw const ConfigurationFailure(
            'A noStore query cannot be watched.',
          );
        }
        if (chosen == ReadMode.cacheOnly && pollInterval != null) {
          throw const ConfigurationFailure('A cacheOnly query cannot poll.');
        }
        _open(query).addWatcher(controller, chosen, pollInterval);
      } on DataFailure catch (failure, stack) {
        controller
          ..addError(failure, stack)
          ..close();
      }
    });
  }

  /// Watches a query that needs the value of another one.
  ///
  /// [child] builds the second query from the parent's value. Put the values it
  /// uses in the child's key. When they change, the old child is no longer
  /// watched and the new one is. Return `null` if there is nothing to load.
  ///
  /// Until the parent has a value, snapshots are empty and carry the parent's
  /// activity and failure.
  Stream<DataSnapshot<C>> watchDependent<P, C>(
    DataQuery<P> parent,
    DataQuery<C>? Function(P value) child,
  ) {
    _checkOpen();
    return Stream<DataSnapshot<C>>.multi((controller) {
      StreamSubscription<DataSnapshot<C>>? childSubscription;
      QueryKey? childKey;
      DataSnapshot<C>? last;
      var parentDone = false;

      void send(DataSnapshot<C> snapshot) {
        if (snapshot == last) return;
        last = snapshot;
        controller.add(snapshot);
      }

      void stopChild() {
        unawaited(childSubscription?.cancel());
        childSubscription = null;
        childKey = null;
      }

      void onParent(DataSnapshot<P> snapshot) {
        final value = snapshot.value;
        if (value is! Present<P>) {
          stopChild();
          send(
            DataSnapshot(
              value: Absent<C>(),
              freshness: Freshness.none,
              activity: snapshot.activity,
              failure: snapshot.failure,
            ),
          );
          return;
        }
        final DataQuery<C>? next;
        try {
          next = child(value.value);
        } on Object catch (error, stack) {
          stopChild();
          controller.addError(error, stack);
          return;
        }
        if (next == null) {
          stopChild();
          send(DataSnapshot<C>.empty());
          return;
        }
        if (next.key == childKey) return;
        stopChild();
        childKey = next.key;
        if (isClosed) return;
        childSubscription = watch(next).listen(
          send,
          onError: controller.addError,
          onDone: () {
            childSubscription = null;
            if (parentDone) controller.close();
          },
        );
      }

      final parentSubscription = watch(parent).listen(
        onParent,
        onError: controller.addError,
        onDone: () {
          parentDone = true;
          if (childSubscription == null) controller.close();
        },
      );
      controller
        ..onPause = () {
          parentSubscription.pause();
          childSubscription?.pause();
        }
        ..onResume = () {
          parentSubscription.resume();
          childSubscription?.resume();
        }
        ..onCancel = () {
          stopChild();
          return parentSubscription.cancel();
        };
    });
  }

  /// Returns what is in memory for [query] without starting a request or
  /// reading from disk.
  DataSnapshot<T> peek<T>(DataQuery<T> query) =>
      query._withType(_peek) as DataSnapshot<T>;

  DataSnapshot<T> _peek<T>(DataQuery<T> query) {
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
    _disk?.invalidate(scope, KeySelection(key, exact: exact));
    for (final entry in _match(key, exact)) {
      entry.invalidate(dropValue: false);
    }
  }

  /// Removes the cached value for [key].
  ///
  /// Works like [invalidate], but the old value is no longer shown while a new
  /// one loads. It is removed from disk as well. Records of a
  /// [DataQuery.owner] belong to your app, so they stay and are still shown.
  void evict(QueryKey key, {bool exact = true}) {
    _checkOpen();
    _disk?.remove(scope, KeySelection(key, exact: exact));
    for (final entry in _match(key, exact)) {
      entry.invalidate(dropValue: true);
    }
  }

  /// Works like [invalidate] for every query that has any of [tags].
  void invalidateTags(Set<String> tags) {
    _checkOpen();
    _disk?.invalidate(scope, TagSelection(tags));
    _invalidateWhere(_session, (entry) => entry.tags.any(tags.contains));
  }

  /// Reloads watched data that is out of date or failed to load.
  ///
  /// Call this when the app returns to the foreground or the connection comes
  /// back. Requests are spread over [spread], waiting retries go out now, and
  /// calling it several times in a row has no extra effect.
  void revalidate({Duration spread = const Duration(seconds: 1)}) {
    _checkOpen();
    for (final entry in _session.entries.values.toList()) {
      entry.reloadAfter(spread * _random.nextDouble());
    }
    for (final link in _links.toList()) {
      link._extension.revalidate(spread * _random.nextDouble());
    }
  }

  /// Sends a write.
  ///
  /// The returned handle reports how it ends. Nothing is thrown for a failed
  /// write, so check [MutationHandle.outcome]. Queries that [mutation]
  /// invalidates are out of date before the outcome is reported.
  ///
  /// Pass an [operationId] to use your own ID, such as the ID of a sale. It must
  /// be unique among the writes in progress.
  ///
  /// Writes are not saved to disk, even with a [ClientConfig.store]. If the app
  /// stops, unsent ones are lost.
  MutationHandle<R> mutate<I, R>(
    DataMutation<I, R> mutation,
    I input, {
    String? operationId,
  }) {
    _checkOpen();
    mutation.retry._validate();
    if (mutation.timeout <= Duration.zero) {
      throw const ConfigurationFailure('timeout must be longer than zero.');
    }
    final session = _session;
    final id = operationId ?? _newId();
    final active = session.work.whereType<_MutationRun<Object?, Object?>>();
    if (active.any((other) => other.id == id)) {
      throw const ConfigurationFailure(
        'A write with this operationId is already in progress.',
      );
    }
    // Call these now, so an error reaches the caller before anything is sent.
    final lane = mutation.lane?.call(input);
    final keys = mutation.invalidatesKeys?.call(input) ?? const <QueryKey>[];
    final run = _MutationRun<I, R>(
      this,
      session,
      mutation,
      input,
      id,
      lane,
      keys,
    );
    if (active.length >= config.maxConcurrentMutations + config.maxWaiting) {
      run.outcome.complete(MutationRejected._(const CapacityFailure()));
      return MutationHandle._(run);
    }
    run._beginEdits();
    session.work.add(run);
    if (lane == null) {
      run.start();
    } else {
      final queue = session.lanes.putIfAbsent(lane, () => [])..add(run);
      if (queue.length == 1) run.start();
    }
    return MutationHandle._(run);
  }

  /// Opens a list that is loaded page by page.
  ///
  /// Loading starts with the first page, or with the one at [from]. Close the
  /// pager when it is no longer shown.
  Pager<T, C> openPages<T, C extends Object>(
    InfiniteDataQuery<T, C> query, {
    C? from,
  }) {
    _checkOpen();
    return Pager._(this, query, from);
  }

  /// Switches to another user, tenant or access level.
  ///
  /// The switch takes effect before this method returns. Reads that are still
  /// waiting fail with a [ScopeChangedFailure], streams end, and results still
  /// on their way are ignored. Writes that were not sent are rejected, and
  /// those being sent are reported as uncertain.
  ///
  /// With [purge], the old scope's values are removed from memory and disk.
  /// Without it they stay, so switching back is quick. They are not visible in
  /// the meantime.
  ///
  /// The returned future completes when the disk is done too. It fails with a
  /// [StorageFailure] if old values may still be on disk. Records of a
  /// [DataQuery.owner] belong to your app: delete them after this completes,
  /// because nothing saves to them for the old scope anymore.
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
    for (final link in _links.toList()) {
      link._extension.scopeChanged();
    }
    for (final entry in old.entries.values.toList()) {
      entry.detach(const ScopeChangedFailure(), keepValue: !purge);
    }
    old
      ..detachWork(const ScopeChangedFailure())
      .._signInFailed = false;
    if (old.entries.isEmpty && identical(_parked[old.scope], old)) {
      _parked.remove(old.scope);
    }
    config.entities?.changeScope(newScope, purge: purge);
    final saves = old.saves.values.toList();
    final clearing = purge ? _disk?.clear(old.scope) : null;
    if (saves.isEmpty) return clearing ?? Future.value();
    final saving = _bounded(
      Future.wait(saves).then((_) {}),
      onTimeout: () => throw const StorageFailure(),
      onError: (error) => throw StorageFailure(cause: error),
    );
    return Future.wait([saving, ?clearing]).then((_) {});
  }

  /// Connects something that must follow this client, such as live updates.
  ClientLink attach(ClientExtension extension) {
    _checkOpen();
    final link = ClientLink._(this, extension);
    _links.add(link);
    return link;
  }

  /// Adds an observer. It receives events until [removeObserver] is called.
  void addObserver(DataObserver observer) => _observers.add(observer);

  /// Removes an observer.
  void removeObserver(DataObserver observer) => _observers.remove(observer);

  /// Stops all work and removes all values from memory. Repeated calls do
  /// nothing.
  ///
  /// Waiting reads fail with a [ClosedFailure] and streams end. Requests are
  /// told to cancel, and results that still arrive are ignored. Writes end as
  /// they do on [changeScope].
  ///
  /// The returned future completes when values are saved to disk. You can then
  /// close the store and your database.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() {
    final saves = <Future<void>>[];
    for (final link in _links.toList()) {
      link._extension.clientClosed();
    }
    _links.clear();
    for (final session in [_session, ..._parked.values]) {
      for (final entry in session.entries.values.toList()) {
        entry.detach(const ClosedFailure(), keepValue: false);
      }
      session.detachWork(const ClosedFailure());
      saves.addAll(session.saves.values);
    }
    _parked.clear();
    config.entities?.close();
    _reads.clear();
    _writes.clear();
    return Future.wait([
      if (saves.isNotEmpty)
        _bounded(
          Future.wait(saves).then((_) {}),
          onTimeout: () {},
          onError: (_) {},
        ),
      ?_disk?.drain(),
    ]).then((_) {});
  }

  /// Waits for [work], but no longer than the disk is allowed to take.
  Future<R> _bounded<R>(
    Future<R> work, {
    required R Function() onTimeout,
    required R Function(Object error) onError,
  }) {
    final result = Completer<R>();
    void end(FutureOr<R> Function() value) {
      if (!result.isCompleted) result.complete(Future.sync(value));
    }

    final timer = _schedule(config.storeTimeout, () => end(onTimeout));
    work.then(
      (value) {
        timer.cancel();
        end(() => value);
      },
      onError: (Object error) {
        timer.cancel();
        end(() => onError(error));
      },
    );
    return result.future;
  }

  void _checkOpen() {
    if (isClosed) throw const ClosedFailure();
  }

  /// The mode for one read. An explicit choice comes first.
  ReadMode _modeOf(DataQuery<Object?> query, ReadMode? mode) =>
      mode ??
      (query.policy ??
              _session.entries[query.key]?.policy ??
              config.defaultPolicy)
          .mode;

  /// Starts a read. Returns its result and a way to cancel it.
  (Future<T>, void Function()) _read<T>(
    DataQuery<T> query,
    ReadMode? requestedMode,
    RequestPriority priority,
  ) {
    _checkOpen();
    query.policy?.validate();
    final mode = _modeOf(query, requestedMode);
    if (mode == ReadMode.noStore) {
      if (query._batch != null) {
        throw const ConfigurationFailure('A batched query cannot be noStore.');
      }
      final read = _PrivateRead<T>(this, _session, query, priority);
      return (read.completer.future, read.cancel);
    }
    final entry = _open(query);
    if (!entry.isRestoring) {
      final cached = entry.readCached(mode);
      if (cached is Present<T>) return (Future.value(cached.value), () {});
    }
    return _wait(
      entry,
      priority,
      mode: mode,
      allowsFallback:
          mode == ReadMode.networkFirst ||
          mode == ReadMode.cacheFirst && entry.policy.staleIfError,
    );
  }

  /// Waits for [entry]'s request, starting it if needed.
  (Future<T>, void Function()) _wait<T>(
    _Entry<T> entry,
    RequestPriority priority, {
    ReadMode mode = ReadMode.networkOnly,
    bool allowsFallback = false,
    bool supersede = false,
  }) {
    final caller = Zone.current[_executionZoneKey];
    final parent =
        caller is _Execution<Object?> &&
            identical(caller.client, this) &&
            caller.sending &&
            !caller.settled
        ? caller
        : null;
    final target = entry.job?.execution;
    if (parent != null &&
        target != null &&
        (identical(target, parent) || target.waitsFor(parent))) {
      throw const ConfigurationFailure(
        'Queries wait for each other. A fetcher must not read its own query, '
        'directly or through another one.',
      );
    }
    final waiter = entry.addWaiter(
      parent != null && parent.priority.index < priority.index
          ? parent.priority
          : priority,
      mode: mode,
      allowsFallback: allowsFallback,
      supersede: supersede,
    );
    final future = waiter.completer.future;
    return (
      parent == null ? future : parent.waitFor(entry, future),
      () => entry.cancelWaiter(waiter),
    );
  }

  void _invalidateWhere(
    _Session session,
    bool Function(_Entry<Object?> entry) test,
  ) {
    for (final entry in session.entries.values.where(test).toList()) {
      entry.invalidate(dropValue: false);
    }
  }

  EntityHost get _entities =>
      config.entities ??
      (throw const ConfigurationFailure(
        'Shared records need a place. Set ClientConfig.entities to an '
        'EntityStore.',
      ));

  /// Removes an unused value from memory. A copy on disk stays.
  void _forget(QueryKey key) {
    final entry = _session.entries[key];
    if (entry != null && _inactive.contains(entry)) {
      entry._evict('notKept');
    }
  }

  void _pumpAll() {
    _reads.pump();
    _writes.pump();
  }

  /// Browsers run timers longer than about 24 days immediately, so long waits
  /// are cut short. Callbacks must check whether their time has come.
  Timer _schedule(Duration delay, void Function() callback) {
    const longest = Duration(days: 20);
    return _clock.schedule(delay > longest ? longest : delay, callback);
  }

  static Random _secureRandom() {
    try {
      return Random.secure();
    } on Object {
      // Node programs often replace `self`, and then this throws a JavaScript
      // error. Ids must be unique but not secret, so plain numbers will do.
      return Random();
    }
  }

  String _newId() => [
    for (var i = 0; i < 16; i++)
      _idSource.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();

  _Entry<T> _open<T>(DataQuery<T> query) {
    _checkOpen();
    query.policy?.validate();
    if (query.codec != null && query.owner != null) {
      throw const ConfigurationFailure(
        'A query has either a codec or an owner. Records of an owner are '
        'already saved.',
      );
    }
    if (query.entities != null && query.owner != null) {
      throw const ConfigurationFailure(
        'A query has either entities or an owner, because only one of them can '
        'hold the current value.',
      );
    }
    final existing = _session.entries[query.key];
    if (existing != null) {
      final entry = _typed(existing, query)..use(query);
      if (entry.uses < 16) entry.uses++;
      return entry;
    }
    final entry = _Entry<T>(this, _session, query)..uses = 1;
    _session.entries[query.key] = entry;
    entry.restore();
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

  void _emit(
    DataEventKind kind,
    String? label, {
    _Execution<Object?>? run,
    int? query,
    int? trace,
    DataCause? cause,
    Duration? duration,
    String? reason,
    int? count,
  }) {
    if (_observers.isEmpty) return;
    final event = DataEvent(
      kind: kind,
      timestamp: _clock.elapsed(),
      label: label,
      duration: duration,
      trace: run?.trace ?? trace,
      parent: run?.parent,
      query: query,
      cause: cause,
      attempt: run == null || run.attempt == 0 ? null : run.attempt,
      reason: reason,
      count: count,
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
