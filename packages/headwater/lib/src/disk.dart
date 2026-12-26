part of 'client.dart';

/// Uses the [CacheStore], one call at a time.
///
/// Calls are queued at the moment of the change they belong to. A late write
/// can therefore never undo a later removal.
final class _Disk {
  _Disk(this.client, this.store);

  /// How many writes pass between clean-ups. The first write cleans up too.
  static const int _writesPerPrune = 100;

  final DataClient client;
  final CacheStore store;
  Future<void> _tail = Future.value();
  int _writes = 0;

  /// Whether the current call takes too long. Reads then skip the disk, and
  /// writes become removals, so that values do not pile up in memory.
  bool _stuck = false;

  /// Removals that replaced a write and are the last queued call for their key.
  final Set<(DataScope, QueryKey)> _dropped = {};

  Duration get _limit => client.config.storeTimeout;

  Future<R> _run<R>(Future<R> Function() action) {
    final done = Completer<R>();
    final previous = _tail;
    _tail = done.future.then((_) {}, onError: (_) {});
    previous.then((_) async {
      final timer = client._schedule(_limit, () => _stuck = true);
      try {
        done.complete(await action());
      } on Object catch (error, stack) {
        done.completeError(error, stack);
      } finally {
        timer.cancel();
        _stuck = false;
      }
    });
    return done.future;
  }

  /// Runs a call whose failure costs no more than a cached value.
  void _try(String? label, Future<void> Function() action) {
    _run(action).then(
      (_) {},
      onError: (_) => client._emit(DataEventKind.storageFailed, label),
    );
  }

  /// Reads a stored value. Never fails, and gives up when the disk is slow.
  Future<StoredValue?> read(DataScope scope, QueryKey key, String? label) {
    if (_stuck) return Future.value();
    return _bounded(
      _run(() => store.read(scope, key)),
      onTimeout: () => null,
      onError: (_) {
        client._emit(DataEventKind.storageFailed, label);
        return null;
      },
    );
  }

  void write(
    DataScope scope,
    QueryKey key,
    String? label,
    StoredValue Function() encode,
  ) {
    // Whenever the new value is not saved, the older copy has to go. It would
    // otherwise come back after a restart.
    final id = (scope, key);
    if (_stuck) {
      client._emit(DataEventKind.storageFailed, label);
      if (!_dropped.add(id)) return;
      return _try(label, () {
        _dropped.remove(id);
        return store.remove(scope, KeySelection(key));
      });
    }
    _dropped.remove(id);
    _try(label, () async {
      try {
        await store.write(scope, key, encode());
      } on Object {
        await store.remove(scope, KeySelection(key));
        rethrow;
      }
    });
    if (_writes++ % _writesPerPrune == 0) {
      _try(null, () => store.prune(client._clock.nowUtc()));
    }
  }

  void invalidate(DataScope scope, StoreSelection selection) =>
      _try(null, () => store.invalidate(scope, selection));

  void remove(DataScope scope, StoreSelection selection) =>
      _try(null, () => store.remove(scope, selection));

  /// Fails with a [StorageFailure] if the values may still be there.
  Future<void> clear(DataScope scope) => _bounded(
    _run(() => store.clear(scope)),
    onTimeout: () => throw const StorageFailure(),
    onError: (error) => throw StorageFailure(cause: error),
  );

  /// Waits for queued calls, but not forever.
  Future<void> drain() => _bounded(_tail, onTimeout: () {}, onError: (_) {});

  Future<R> _bounded<R>(
    Future<R> work, {
    required R Function() onTimeout,
    required R Function(Object error) onError,
  }) => client._bounded(work, onTimeout: onTimeout, onError: onError);
}
