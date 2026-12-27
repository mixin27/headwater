import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_sync/headwater_sync.dart';
import 'package:path/path.dart' as p;

import 'report.dart';

typedef _Json = Map<String, Object?>;

final _shelves = SyncCollection<_Json>(
  name: 'shelves',
  id: (shelf) => shelf['id']! as String,
  toJson: (shelf) => shelf,
  fromJson: (json) => json,
);
final _edits = RecordEdits(_shelves);

/// Applies each write once, and loses some answers.
class _Server {
  _Server(int shelves, {required this.loss}) {
    for (var i = 0; i < shelves; i++) {
      _records['$i'] = RemoteRecord(_shelves.ref('$i'), {
        'id': '$i',
        'edits': 0,
        'last': 0,
      }, revision: 1);
    }
  }

  /// The share of requests whose answer never arrives.
  final double loss;
  final Random _random = Random(1);
  final Map<String, RemoteRecord> _records = {};
  final Map<String, SendResult> _receipts = {};
  bool isConnected = true;
  int requests = 0;
  int repeats = 0;
  int conflicts = 0;

  /// The numbers of the edits, in the order in which they were done.
  final List<int> done = [];

  Map<String, _Json> get shelves =>
      _records.map((id, record) => MapEntry(id, record.data!));

  late final SyncBackend backend = SyncBackend.batched(
    maxBatch: 50,
    sendAll: (entries, _) async {
      if (!isConnected) throw const TransportFailure(TransportProblem.offline);
      requests++;
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final results = {for (final entry in entries) entry.id: _handle(entry)};
      if (_random.nextDouble() < loss) {
        throw const TransportFailure(TransportProblem.interrupted);
      }
      return results;
    },
    pull: (_, cursor, _) async => PullPage(
      cursor == null ? _records.values.toList() : const [],
      cursor: 'end',
    ),
    remembersFor: const Duration(days: 1),
  );

  SendResult _handle(OutboxEntry entry) {
    final receipt = _receipts[entry.id];
    if (receipt != null) {
      repeats++;
      return receipt;
    }
    final input = entry.operations.single.input;
    final record = _records[input['id']]!;
    if (entry.revisionOf(record.ref) != record.revision) {
      conflicts++;
      return SendConflict([record]);
    }
    final fields = input['fields']! as _Json;
    done.add(fields['last']! as int);
    final next = RemoteRecord(record.ref, {
      ...record.data!,
      ...fields,
    }, revision: record.revision! + 1);
    _records[record.ref.id] = next;
    return _receipts[entry.id] = SendAccepted(records: [next]);
  }
}

/// Real time that jumps ahead at each restart, past what the last process had
/// reserved.
class _Clock implements Clock {
  _Clock(this._ahead);

  final Duration _ahead;
  final SystemClock _clock = SystemClock();

  @override
  DateTime nowUtc() => _clock.nowUtc().add(_ahead);

  @override
  Duration elapsed() => _clock.elapsed();

  @override
  Timer schedule(Duration delay, void Function() callback) =>
      _clock.schedule(delay, callback);
}

class _Device {
  _Device(File file, _Server server, int run)
    : _database = HeadwaterDatabase(NativeDatabase(file)),
      client = DataClient(
        config: ClientConfig(clock: _Clock(Duration(minutes: run))),
      ) {
    sync = SyncEngine(
      client,
      store: DriftSyncStore(_database),
      backend: server.backend,
      collections: [_shelves],
      operations: [_edits.operation],
      feeds: const [
        SyncFeed('stock', collections: {'shelves'}),
      ],
      policy: const SyncPolicy(
        baseDelay: Duration(milliseconds: 10),
        maxDelay: Duration(milliseconds: 100),
      ),
    );
  }

  final HeadwaterDatabase _database;
  final DataClient client;
  late final SyncEngine sync;

  /// Stops without finishing what is running.
  Future<void> crash() async {
    await client.close();
    // SQLite frees the lock of a process that ended, but this one goes on. So
    // let the running transaction end.
    await _database.transaction(() async {});
    await _database.close();
  }

  Future<String> check() async {
    final result = await _database
        .customSelect('PRAGMA integrity_check')
        .getSingle();
    return result.data.values.single! as String;
  }
}

/// Makes [edits] edits of [shelves] records without a connection, then sends
/// them while answers get lost and the app stops [restarts] times.
Future<Report> measureOutbox({
  int edits = 10000,
  int shelves = 100,
  int restarts = 5,
}) async {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final report = Report();
  final folder = Directory.systemTemp.createTempSync('headwater_outbox');
  final file = File(p.join(folder.path, 'data.sqlite'));
  final server = _Server(shelves, loss: 0.1);
  try {
    var device = _Device(file, server, 0);
    await device.sync.syncNow();
    server.isConnected = false;
    final saves = <int>[];
    final watch = Stopwatch()..start();
    final ids = <String>{};
    for (var i = 1; i <= edits; i++) {
      final start = watch.elapsedMicroseconds;
      final entry = await device.sync.edit(
        _edits,
        '${i % shelves}',
        (shelf) => {...shelf, 'edits': (shelf['edits']! as int) + 1, 'last': i},
      );
      saves.add(watch.elapsedMicroseconds - start);
      ids.add(entry!.id);
    }
    report.time('saving one edit', saves);
    await device.crash();

    server.isConnected = true;
    watch.reset();
    var oldest = Duration.zero;
    for (var run = 1; run <= restarts + 1; run++) {
      device = _Device(file, server, run);
      final target = edits * run ~/ (restarts + 1);
      while (true) {
        final SyncStatus(:oldestAt, :isDone) = await device.sync.status();
        if (oldestAt != null) {
          final age = DateTime.timestamp().difference(oldestAt);
          if (age > oldest) oldest = age;
        }
        if (run <= restarts ? server.done.length >= target : isDone) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (run <= restarts) await device.crash();
    }
    watch.stop();

    final status = await device.sync.status();
    final shown = {
      for (final record in await device.sync.readAll(_shelves))
        record.id: record.value,
    };
    final entries = await device.sync.outbox();
    report
      ..add('time to send $edits', '${watch.elapsedMilliseconds} ms')
      ..add('highest age of an unsent edit', '${oldest.inMilliseconds} ms')
      ..add('requests', server.requests)
      ..add('edits that were sent again', server.repeats)
      ..check('all edits are done', status.isDone)
      ..check('no edit is lost', server.done.length == edits)
      ..check('no edit is done twice', server.done.toSet().length == edits)
      ..check('edits are no conflict with themselves', server.conflicts == 0)
      ..check(
        'the outbox knows every edit',
        entries.map((entry) => entry.id).toSet().containsAll(ids),
      )
      ..check('answers got lost', server.repeats > 0)
      ..check(
        'the device shows what the server has',
        '${shown['1']}' == '${server.shelves['1']}' &&
            shown.entries.every(
              (record) => '${record.value}' == '${server.shelves[record.key]}',
            ),
      )
      ..check('the file is intact', await device.check() == 'ok');
    await device.sync.close();
    await device.crash();
  } finally {
    folder.deleteSync(recursive: true);
  }
  return report;
}
