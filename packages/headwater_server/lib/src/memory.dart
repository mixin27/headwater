import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';

import 'json.dart';
import 'store.dart';

typedef _Entry = ({
  int position,
  (String, String) key,
  WriteSource? source,
  DateTime at,
});

final _random = Random.secure();

String _newEpoch() => [
  for (var i = 0; i < 4; i++)
    _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'),
].join();

final class _Partition {
  String epoch = _newEpoch();
  int position = 0;
  int oldest = 0;
  int floor = 0;

  /// The records, each with the position of its last change.
  final Map<(String, String), (StoredRecord, int)> records = {};
  List<_Entry> log = [];
  final Map<(String, String), (String digest, String json, DateTime at)>
  receipts = {};

  /// Runs one transaction after the other.
  Future<void> queue = Future.value();

  Future<T> run<T>(Future<T> Function() work) {
    final result = queue.then((_) => work());
    queue = result.then((_) {}, onError: (_) {});
    return result;
  }
}

/// The order of the bytes, as in PostgreSQL.
int _compare(String a, String b) {
  final (left, right) = (utf8.encode(a), utf8.encode(b));
  for (var i = 0; i < left.length && i < right.length; i++) {
    if (left[i] != right[i]) return left[i] - right[i];
  }
  return left.length - right.length;
}

int _compareKeys((String, String) a, (String, String) b) {
  final byCollection = _compare(a.$1, b.$1);
  return byCollection != 0 ? byCollection : _compare(a.$2, b.$2);
}

StoredRecord _copy(StoredRecord record) => StoredRecord(
  collection: record.collection,
  id: record.id,
  revision: record.revision,
  value: record.value == null ? null : copyJson(record.value!),
);

/// Keeps everything in memory, for tests. All data is lost when the process
/// ends, so never use it for real writes.
final class MemoryStore<Db> implements SyncStore<Db> {
  /// Creates an empty store. Operations get [db], which it does not use itself.
  /// What they do with it is not undone if a write fails.
  MemoryStore(this.db);

  /// What operations get.
  final Db db;

  final Map<String, _Partition> _partitions = {};
  final Set<void Function(String?, Set<String>?)> _listeners = {};

  _Partition _partition(String name) =>
      _partitions.putIfAbsent(name, _Partition.new);

  @override
  Future<T> read<T>(
    String partition,
    Future<T> Function(StoreReader reader) work,
  ) {
    final of = _partition(partition);
    return of.run(() => work(_Reader(of)));
  }

  @override
  Future<T> write<T>(
    String partition,
    Future<T> Function(StoreWriter<Db> writer) work,
  ) {
    final of = _partition(partition);
    return of.run(() async {
      final writer = _Writer(of, db);
      final result = await work(writer);
      // Nothing changes before the end, so there is nothing to undo.
      for (final commit in writer.commits) {
        commit();
      }
      for (final collections in writer.changed) {
        for (final listener in _listeners.toList()) {
          listener(partition, collections);
        }
      }
      return result;
    });
  }

  @override
  Future<Future<void> Function()> listen(
    void Function(String? partition, Set<String>? collections) onChange,
  ) async {
    _listeners.add(onChange);
    return () async => _listeners.remove(onChange);
  }

  @override
  Future<void> prune({
    required DateTime changes,
    required DateTime receipts,
  }) async {
    for (final partition in _partitions.values.toList()) {
      await partition.run(() async {
        partition.receipts.removeWhere(
          (_, saved) => saved.$3.isBefore(receipts),
        );
        final old = partition.log.where((entry) => entry.at.isBefore(changes));
        if (old.isEmpty) return;
        final cut = partition.oldest = old.last.position;
        partition.log = [
          for (final entry in partition.log)
            if (entry.position > cut) entry,
        ];
        partition.records.removeWhere((_, saved) {
          final (record, position) = saved;
          if (record.value != null || position > cut) return false;
          partition.floor = max(partition.floor, record.revision);
          return true;
        });
      });
    }
  }

  @override
  Future<void> resetAfterRestore() async {
    for (final partition in _partitions.values.toList()) {
      await partition.run(() async {
        partition
          ..epoch = _newEpoch()
          ..floor += revisionStep
          ..records.updateAll((_, saved) {
            final (record, position) = saved;
            return (
              StoredRecord(
                collection: record.collection,
                id: record.id,
                revision: record.revision + revisionStep,
                value: record.value,
              ),
              position,
            );
          });
      });
    }
    for (final listener in _listeners.toList()) {
      listener(null, null);
    }
  }
}

final class _Reader implements StoreReader {
  _Reader(this._partition);

  final _Partition _partition;

  @override
  Future<PartitionState> state() async => (
    epoch: _partition.epoch,
    position: _partition.position,
    oldest: _partition.oldest,
  );

  @override
  Future<List<StoredRecord>> existing(
    List<String> collections,
    ({String collection, String id})? after,
    int limit,
  ) async {
    final start = after == null ? null : (after.collection, after.id);
    final keys = [
      for (final MapEntry(:key, value: (record, _))
          in _partition.records.entries)
        if (record.value != null &&
            collections.contains(key.$1) &&
            (start == null || _compareKeys(key, start) > 0))
          key,
    ]..sort(_compareKeys);
    return [
      for (final key in keys.take(limit)) _copy(_partition.records[key]!.$1),
    ];
  }

  @override
  Future<ChangePage> changes(
    List<String> collections,
    int position,
    int limit,
    String principal,
  ) async {
    final log = [
      for (final entry in _partition.log)
        if (entry.position > position && collections.contains(entry.key.$1))
          entry,
    ];
    var end = _partition.position;
    if (log.length > limit) {
      final next = log[limit].position;
      end = log
          .lastWhere((entry) => entry.position < next, orElse: () => log[limit])
          .position;
    }
    return (
      records: [
        for (final key in {
          for (final entry in log)
            if (entry.position <= end) entry.key,
        })
          ChangedRecord(
            _copy(_partition.records[key]!.$1),
            {
              for (final entry in log)
                if (entry case (
                  key: final changed,
                  :final source?,
                  position: _,
                  at: _,
                ) when changed == key && source.principal == principal)
                  source.write,
            }.toList(),
          ),
      ],
      position: end,
      hasMore: log.any((entry) => entry.position > end),
    );
  }
}

final class _Writer<Db> implements StoreWriter<Db> {
  _Writer(this._partition, this.db);

  final _Partition _partition;
  final List<void Function()> commits = [];
  final List<Set<String>> changed = [];

  @override
  final Db db;

  @override
  Future<SavedReceipt?> receipt(String principal, String id) async =>
      switch (_partition.receipts[(principal, id)]) {
        (final digest, final json, _) => (
          digest: digest,
          receipt: Receipt.fromJson(jsonDecode(json) as Json),
        ),
        null => null,
      };

  @override
  Future<void> saveReceipt(
    String principal,
    String id,
    SavedReceipt receipt,
  ) async {
    final saved = (
      receipt.digest,
      jsonEncode(receipt.receipt.toJson()),
      clock.now(),
    );
    commits.add(() => _partition.receipts[(principal, id)] = saved);
  }

  @override
  Future<StoredRecord?> record(String collection, String id) async =>
      switch (_partition.records[(collection, id)]) {
        (final record, _) => _copy(record),
        null => null,
      };

  @override
  Future<T> attempt<T>(Future<T> Function() work) => work();

  @override
  Future<List<StoredRecord>> save(
    List<RecordChange> changes,
    WriteSource? source,
  ) async {
    final position = _partition.position + 1;
    final records = [
      for (final (:collection, :id, :value) in changes)
        StoredRecord(
          collection: collection,
          id: id,
          revision:
              (_partition.records[(collection, id)]?.$1.revision ??
                  _partition.floor) +
              1,
          value: value,
        ),
    ];
    changed.add({for (final change in changes) change.collection});
    commits.add(() {
      _partition.position = position;
      for (final record in records) {
        final key = (record.collection, record.id);
        _partition.records[key] = (_copy(record), position);
        _partition.log.add((
          position: position,
          key: key,
          source: source,
          at: clock.now(),
        ));
      }
    });
    return records;
  }
}
