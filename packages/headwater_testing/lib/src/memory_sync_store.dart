import 'dart:async';

import 'package:headwater_core/headwater_core.dart';

/// A [DurableSyncStore] in memory that can fail.
///
/// Give the same store to a second engine to test a restart.
final class MemorySyncStore implements DurableSyncStore {
  Map<DataScope, _Data> _scopes = {};
  Future<void> _last = Future.value();

  /// If set, every call throws this.
  Object? failure;

  /// If set, writes throw this after they ran, like a full disk.
  Object? commitFailure;

  /// How many writes were saved.
  int commits = 0;

  @override
  Future<R> read<R>(Future<R> Function(SyncReader reader) action) =>
      _inOrder(() => action(_Access(_scopes)));

  @override
  Future<R> write<R>(Future<R> Function(SyncWriter writer) action) =>
      _inOrder(() async {
        final copy = _scopes.map((scope, data) => MapEntry(scope, data.copy()));
        final result = await action(_Access(copy));
        _throwIf(commitFailure);
        _scopes = copy;
        commits++;
        return result;
      });

  Future<R> _inOrder<R>(Future<R> Function() action) {
    final result = _last.then((_) {
      _throwIf(failure);
      return action();
    });
    _last = result.then((_) {}, onError: (_) {});
    return result;
  }

  static void _throwIf(Object? failure) {
    // Tests choose what is thrown.
    // ignore: only_throw_errors
    if (failure != null) throw failure;
  }
}

final class _Data {
  Map<RecordRef, StoredRecord> records = {};
  Map<String, StoredEntry> entries = {};
  Map<String, StoredCheckpoint> checkpoints = {};
  Map<(String, RecordRef), StoredRecord> staged = {};
  Map<RecordRef, String> ids = {};

  _Data copy() => _Data()
    ..records = {...records}
    ..entries = {...entries}
    ..checkpoints = {...checkpoints}
    ..staged = {...staged}
    ..ids = {...ids};
}

final class _Access implements SyncWriter {
  _Access(this._scopes);

  final Map<DataScope, _Data> _scopes;

  _Data _of(DataScope scope) => _scopes[scope] ??= _Data();

  List<StoredEntry> _entries(
    DataScope scope,
    bool Function(StoredEntry entry) test,
  ) =>
      _of(scope).entries.values.where(test).toList()
        ..sort((a, b) => a.sequence.compareTo(b.sequence));

  static List<StoredRecord> _sorted(Iterable<StoredRecord> records) =>
      records.toList()..sort((a, b) => a.ref.id.compareTo(b.ref.id));

  @override
  Future<StoredRecord?> record(DataScope scope, RecordRef ref) async =>
      _of(scope).records[ref];

  @override
  Future<List<StoredRecord>> records(
    DataScope scope,
    String collection,
  ) async => _sorted(
    _of(scope).records.values.where((r) => r.ref.collection == collection),
  );

  @override
  Future<StoredEntry?> entry(DataScope scope, String id) async =>
      _of(scope).entries[id];

  @override
  Future<List<StoredEntry>> entries(
    DataScope scope, {
    Set<OutboxStatus>? statuses,
    bool? shows,
  }) async => _entries(
    scope,
    (entry) =>
        (statuses == null || statuses.contains(entry.status)) &&
        (shows == null || entry.shows == shows),
  );

  @override
  Future<List<StoredEntry>> entriesOn(DataScope scope, RecordRef ref) async =>
      _entries(scope, (entry) => entry.shows && entry.records.contains(ref));

  @override
  Future<List<StoredEntry>> entriesAfter(DataScope scope, String id) async =>
      _entries(scope, (entry) => entry.after.contains(id));

  @override
  Future<List<StoredEntry>> ready(
    DataScope scope, {
    required DateTime now,
    required DateTime latest,
    required int limit,
  }) async {
    final all = _of(scope).entries;
    final records = _of(scope).records;
    bool isBlocked(StoredEntry entry, StoredEntry other) {
      final shared = entry.records.intersection(other.records);
      if (shared.isEmpty) return false;
      if (other.status == OutboxStatus.sending) return true;
      return other.sequence < entry.sequence &&
          other.status.isOpen &&
          (entry.inOrder ||
              shared.any((ref) => records[ref]?.accepted == null));
    }

    return _entries(scope, (entry) {
      if (entry.status != OutboxStatus.waiting) return false;
      final next = entry.nextTryAt;
      if (next != null && next.isAfter(now) && !next.isAfter(latest)) {
        return false;
      }
      return entry.after.every(
            (id) =>
                (all[id]?.status ?? OutboxStatus.confirmed) ==
                OutboxStatus.confirmed,
          ) &&
          !all.values.any((other) => isBlocked(entry, other));
    }).take(limit).toList();
  }

  @override
  Future<DateTime?> nextTime(DataScope scope, DateTime now) async {
    DateTime? first;
    for (final entry in _of(scope).entries.values) {
      final time = switch (entry.status) {
        OutboxStatus.waiting => entry.nextTryAt,
        OutboxStatus.sending => entry.leaseUntil,
        _ => null,
      };
      if (time == null || !time.isAfter(now)) continue;
      if (first == null || time.isBefore(first)) first = time;
    }
    return first;
  }

  @override
  Future<Map<OutboxStatus, int>> counts(DataScope scope) async {
    final counts = <OutboxStatus, int>{};
    for (final entry in _of(scope).entries.values) {
      counts.update(entry.status, (n) => n + 1, ifAbsent: () => 1);
    }
    return counts;
  }

  @override
  Future<int> lastSequence(DataScope scope) async {
    var last = 0;
    for (final entry in _of(scope).entries.values) {
      if (entry.sequence > last) last = entry.sequence;
    }
    return last;
  }

  @override
  Future<StoredCheckpoint?> checkpoint(DataScope scope, String feed) async =>
      _of(scope).checkpoints[feed];

  @override
  Future<List<StoredRecord>> staged(DataScope scope, String feed) async =>
      _sorted([
        for (final MapEntry(:key, :value) in _of(scope).staged.entries)
          if (key.$1 == feed) value,
      ]);

  @override
  Future<String?> assignedId(DataScope scope, RecordRef ref) async =>
      _of(scope).ids[ref];

  @override
  Future<void> putRecord(DataScope scope, StoredRecord record) async =>
      _of(scope).records[record.ref] = record;

  @override
  Future<void> removeRecord(DataScope scope, RecordRef ref) async =>
      _of(scope).records.remove(ref);

  @override
  Future<void> putEntry(DataScope scope, StoredEntry entry) async =>
      _of(scope).entries[entry.id] = entry;

  @override
  Future<void> removeFinished(DataScope scope, DateTime before) async =>
      _of(scope).entries.removeWhere(
        (_, entry) =>
            !entry.shows &&
            !entry.status.isOpen &&
            entry.status != OutboxStatus.rejected &&
            entry.changedAt.isBefore(before),
      );

  @override
  Future<void> putCheckpoint(
    DataScope scope,
    String feed,
    StoredCheckpoint? checkpoint,
  ) async {
    final checkpoints = _of(scope).checkpoints;
    checkpoint == null
        ? checkpoints.remove(feed)
        : checkpoints[feed] = checkpoint;
  }

  @override
  Future<void> stage(DataScope scope, String feed, StoredRecord record) async {
    final staged = _of(scope).staged;
    final known = staged[(feed, record.ref)]?.revision;
    final revision = record.revision;
    if (known != null && revision != null && revision < known) return;
    staged[(feed, record.ref)] = record;
  }

  @override
  Future<void> clearStaged(DataScope scope, String feed) async =>
      _of(scope).staged.removeWhere((key, _) => key.$1 == feed);

  @override
  Future<void> putAssignedId(DataScope scope, RecordRef ref, String id) async =>
      _of(scope).ids[ref] = id;

  @override
  Future<void> clear(DataScope scope) async => _scopes.remove(scope);
}
