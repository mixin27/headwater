import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:drift/native.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/headwater_devtools.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:path/path.dart' as p;

import 'report.dart';

/// 1 KiB as JSON.
final String _value = 'x' * 1022;

DataQuery<String> _entry(int i, FutureOr<String> Function(int i) load) =>
    DataQuery(
      key: QueryKey(['entry', i]),
      label: 'entry',
      fetcher: (_) => load(i),
      codec: JsonValueCodec(
        schema: 'entry',
        toJson: (value) => value,
        fromJson: (json) => json! as String,
      ),
      policy: const QueryPolicy(staleTime: Duration(hours: 1)),
    );

/// Measures reads that need no request, next to code without a client.
Future<Report> measureReads({
  int entries = 1000,
  int reads = 20000,
  int runs = 5,
  int consumers = 1000,
}) async {
  final report = Report();
  await _shared(report, consumers);
  await _memory(report, entries: entries, reads: reads, runs: runs);
  await _disk(report, entries: entries, runs: runs);
  await _soak(report, rounds: entries ~/ 10, runs: runs);
  return report;
}

Future<void> _shared(Report report, int consumers) async {
  final client = DataClient();
  var calls = 0;
  final query = _entry(0, (_) async {
    calls++;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return _value;
  });
  await Future.wait([for (var i = 0; i < consumers; i++) client.fetch(query)]);
  report.check('$consumers readers share one request', calls == 1);
  await client.close();
}

Future<void> _memory(
  Report report, {
  required int entries,
  required int reads,
  required int runs,
}) async {
  final random = Random(1);
  final order = [for (var i = 0; i < reads; i++) random.nextInt(entries)];
  final plain = {for (var i = 0; i < entries; i++) i: _value};

  // Without a client: what a repository with a map would do.
  final direct = <int>[];
  // The first run only warms up.
  for (var run = 0; run <= runs; run++) {
    for (final i in order) {
      final watch = Stopwatch()..start();
      await Future.value(plain[i]);
      if (run > 0) direct.add(watch.elapsedMicroseconds);
    }
  }
  report.time('read from a map', direct);

  for (final (name, observe) in [
    ('memory', null),
    (
      'memory, recording',
      (DataClient client) => (DataRecorder(client)..start()).stop,
    ),
    (
      'memory, recording 1 of 100',
      (DataClient client) =>
          (DataRecorder(client, sampling: 0.01)..start()).stop,
    ),
  ]) {
    final client = DataClient(
      config: ClientConfig(maxInactiveQueries: entries),
    );
    final queries = [
      for (var i = 0; i < entries; i++) _entry(i, (_) => _value),
    ];
    for (final query in queries) {
      await client.fetch(query);
    }
    final stop = observe?.call(client);
    final times = <int>[];
    final totals = <int>[];
    for (var run = 0; run <= runs; run++) {
      final total = Stopwatch()..start();
      for (final i in order) {
        final watch = Stopwatch()..start();
        await client.fetch(queries[i]);
        if (run > 0) times.add(watch.elapsedMicroseconds);
      }
      if (run > 0) totals.add(total.elapsedMicroseconds);
    }
    totals.sort();
    report
      ..time('read from $name', times)
      ..add(
        '  each, including events',
        '${(totals[totals.length ~/ 2] * 1000 / reads).round()} ns',
      )
      ..check('95% of $name reads within 5 ms', _p95(times) < 5000);
    stop?.call();
    await client.close();
  }
}

Future<void> _disk(
  Report report, {
  required int entries,
  required int runs,
}) async {
  final folder = Directory.systemTemp.createTempSync('headwater_reads');
  final database = HeadwaterDatabase(
    NativeDatabase(File(p.join(folder.path, 'cache.sqlite'))),
  );
  var calls = 0;
  String load(int i) {
    calls++;
    return _value;
  }

  DataClient open() => DataClient(
    config: ClientConfig(
      store: DriftCacheStore(database),
      maxInactiveQueries: entries,
    ),
  );
  try {
    final writer = open();
    for (var i = 0; i < entries; i++) {
      await writer.fetch(_entry(i, load));
    }
    await writer.close();
    final before = calls;
    final times = <int>[];
    for (var run = 0; run <= runs; run++) {
      // Like a restart: nothing is in memory.
      final client = open();
      for (var i = 0; i < entries; i++) {
        final watch = Stopwatch()..start();
        await client.fetch(_entry(i, load));
        if (run > 0) times.add(watch.elapsedMicroseconds);
      }
      await client.close();
    }
    report
      ..time('read from disk', times)
      ..check('95% of disk reads within 50 ms', _p95(times) < 50000)
      ..check('values on disk need no request', calls == before);
  } finally {
    await database.close();
    folder.deleteSync(recursive: true);
  }
}

/// Listens, reconnects and lets values expire many times.
Future<void> _soak(
  Report report, {
  required int rounds,
  required int runs,
}) async {
  final client = DataClient(
    config: const ClientConfig(
      maxInactiveQueries: 50,
      defaultPolicy: QueryPolicy(
        staleTime: Duration.zero,
        maxAge: Duration(milliseconds: 20),
        retentionTime: Duration(milliseconds: 20),
      ),
    ),
  );
  final recorder = DataRecorder(client)..start();
  var most = 0;
  final sizes = <int>[];
  for (var run = 0; run <= runs; run++) {
    for (var round = 0; round < rounds; round++) {
      final listeners = [
        for (var i = 0; i < 100; i++)
          client
              .watch(
                DataQuery<String>(
                  key: QueryKey(['soak', run, round, i % 50]),
                  fetcher: (_) => _value * 10,
                ),
              )
              .listen(null),
      ];
      await Future<void>.delayed(Duration.zero);
      client.revalidate(spread: Duration.zero);
      await Future<void>.delayed(Duration.zero);
      most = max(most, client.stats.queries);
      for (final listener in listeners) {
        await listener.cancel();
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 60));
    sizes.add(ProcessInfo.currentRss ~/ (1024 * 1024));
  }
  final stats = client.stats;
  report
    ..add('most queries during the soak', most)
    ..add('process memory after each run', '$sizes MB')
    ..check(
      'nothing is left after ${rounds * (runs + 1) * 100} listeners',
      stats.queries == 0 && stats.watchers == 0 && stats.requests == 0,
    )
    ..check('the recording stays bounded', recorder.events.length == 2000);
  await client.close();
}

int _p95(List<int> times) {
  final sorted = [...times]..sort();
  return sorted[((sorted.length - 1) * 0.95).round()];
}
