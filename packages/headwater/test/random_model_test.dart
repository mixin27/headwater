import 'dart:async';
import 'dart:math';

import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _policy = QueryPolicy(
  staleTime: Duration(seconds: 10),
  retentionTime: Duration(days: 1),
  maxAge: Duration(seconds: 60),
  // Limits and timeouts have their own tests.
  timeout: Duration(days: 1),
);

/// What a plain, one-step-at-a-time cache would hold for one key.
class _Model {
  String? value;
  Duration at = Duration.zero;
  bool invalidated = false;

  /// The number of the call whose result may be accepted.
  int? running;
  bool background = false;

  /// Whether the running call replaced one that was out of date.
  bool replacement = false;
  bool nextReplaces = false;

  /// The reads that asked before the running call went out of date.
  int? readsBefore;
  final List<ReadHandle<String>> reads = [];
  int watchers = 0;

  bool get needed => reads.isNotEmpty || watchers > 0;
}

/// Runs random operations against a client and the model. Returns a message
/// with the steps taken if they disagree.
Future<String?> _run(int seed, int steps) async {
  final random = Random(seed);
  final clock = FakeClock();
  final client = DataClient(
    scope: alice,
    config: ClientConfig(
      clock: clock,
      defaultPolicy: _policy,
      maxConcurrentReads: 1000,
      maxBackgroundReads: 1000,
    ),
  );
  final log = <String>[];
  final sources = <FakeSource<String>>[];
  final names = <String>[];
  final problems = <String>[];
  var models = {'x': _Model(), 'y': _Model()};
  final settledReads = <Future<void>>[];
  final subscriptions = <void Function()>[];

  DataQuery<String> item(String key) => DataQuery(
    key: QueryKey([key]),
    fetcher: (context) {
      final source = FakeSource<String>();
      final id = sources.length;
      sources.add(source);
      names.add('${context.scope.principal}/$key/$id');
      final model = models[key]!;
      if (model.running != null) problems.add('second call for $key');
      model
        ..running = id
        ..replacement = model.nextReplaces
        ..nextReplaces = false;
      return source.fetch(context);
    },
  );

  bool usable(_Model m) =>
      m.value != null && clock.elapsed() - m.at < _policy.maxAge;
  bool fresh(_Model m) =>
      usable(m) && !m.invalidated && clock.elapsed() - m.at < _policy.staleTime;
  void release(_Model m) {
    if (m.needed || m.background) return;
    m
      ..running = null
      ..readsBefore = null;
  }

  for (var step = 0; step < steps && problems.isEmpty; step++) {
    final key = random.nextBool() ? 'x' : 'y';
    final model = models[key]!;
    final scope = client.scope.principal;
    switch (random.nextInt(12)) {
      case 0 || 1:
        log.add('read $key');
        final waits = !usable(model);
        final handle = client.start(item(key));
        if (waits) {
          model.reads.add(handle);
        } else if (!fresh(model)) {
          model.background = true;
        }
        settledReads.add(
          handle.result.then<void>((value) {
            if (!value.startsWith('$scope/$key/')) {
              problems.add('read of $scope/$key returned $value');
            }
          }, onError: (Object _) {}),
        );
      case 2:
        log.add('watch $key');
        model.watchers++;
        var last = -1;
        final subscription = client.watch(item(key)).listen((snapshot) {
          final value = snapshot.valueOrNull;
          if (value == null) return;
          if (!value.startsWith('$scope/$key/')) {
            problems.add('watch of $scope/$key saw $value');
          }
          final id = int.parse(value.split('/').last);
          if (id < last) problems.add('watch of $key went back to $value');
          last = id;
        });
        var open = true;
        subscriptions.add(() {
          if (!open) return;
          open = false;
          subscription.cancel();
          if (identical(models[key], model)) {
            model.watchers--;
            release(model);
          }
        });
      case 3 when subscriptions.isNotEmpty:
        log.add('unwatch');
        subscriptions.removeAt(random.nextInt(subscriptions.length))();
      case 4 when model.reads.isNotEmpty:
        log.add('cancel $key');
        final index = random.nextInt(model.reads.length);
        model.reads.removeAt(index).cancel();
        final before = model.readsBefore;
        if (before != null && index < before) model.readsBefore = before - 1;
        release(model);
      case 5 || 6 || 7:
        final open = [
          for (final (i, source) in sources.indexed)
            if (source.openCalls > 0) i,
        ];
        if (open.isEmpty) continue;
        final id = open[random.nextInt(open.length)];
        final fails = random.nextInt(4) == 0;
        log.add('${fails ? 'fail' : 'finish'} ${names[id]}');
        for (final m in models.values.where((m) => m.running == id)) {
          final before = m.readsBefore;
          m
            ..running = null
            ..background = false
            ..readsBefore = null
            ..reads.removeRange(
              0,
              fails ? m.reads.length : before ?? m.reads.length,
            );
          if (!fails) {
            m
              ..value = names[id]
              ..at = clock.elapsed()
              ..invalidated = before != null
              ..nextReplaces = before != null && m.needed;
          }
        }
        // Not awaited: the shared settle below runs what follows.
        unawaited(
          fails ? sources[id].fail(0) : sources[id].succeed(0, names[id]),
        );
      case 8:
        final evict = random.nextBool();
        log.add('${evict ? 'evict' : 'invalidate'} $key');
        if (evict) model.value = null;
        model.invalidated = true;
        if (!evict &&
            model.running != null &&
            model.replacement &&
            model.needed) {
          model.readsBefore ??= model.reads.length;
        } else {
          model
            ..nextReplaces = model.running != null && model.needed
            ..readsBefore = null
            ..background = false
            ..running = null;
        }
        evict
            ? client.evict(QueryKey([key]))
            : client.invalidate(QueryKey([key]));
      case 9 || 10:
        final seconds = random.nextInt(25);
        log.add('advance $seconds');
        clock.advance(Duration(seconds: seconds));
      case 11 when random.nextInt(4) == 0:
        log.add('change scope');
        models = {'x': _Model(), 'y': _Model()};
        await client.changeScope(client.scope == alice ? bob : alice);
      default:
        continue;
    }
    await settle();
    for (final MapEntry(key: name, value: m) in models.entries) {
      final actual = client.peek(item(name));
      final expected = usable(m) ? m.value : null;
      if (actual.valueOrNull != expected) {
        problems.add('$name is ${actual.valueOrNull}, expected $expected');
      }
      if (actual.hasValue && actual.isStale == fresh(m)) {
        problems.add('$name has the wrong freshness');
      }
      if ((actual.activity == FetchActivity.fetching) != (m.running != null)) {
        problems.add('$name activity does not match the running call');
      }
      if (m.reads.isNotEmpty && m.running == null) {
        problems.add('$name has a waiting read and no request');
      }
    }
  }

  await client.close();
  await Future.wait(settledReads).timeout(
    const Duration(seconds: 5),
    onTimeout: () {
      problems.add('a read never settled');
      return const [];
    },
  );
  await settle();
  if (client.stats.toString() != Harness.empty || clock.activeTimers != 0) {
    problems.add('left over: ${client.stats}, ${clock.activeTimers} timers');
  }
  if (problems.isEmpty) return null;
  return 'seed $seed: ${problems.join('; ')}\n${log.join('\n')}';
}

void main() {
  // A failure prints its seed and every step before it.
  test('random operations match a simple cache', () async {
    for (var seed = 0; seed < 300; seed++) {
      final problem = await _run(seed, 80);
      if (problem != null) fail(problem);
    }
  });
}
