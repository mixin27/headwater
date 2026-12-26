import 'dart:math';

import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _patient = QueryPolicy(
  timeout: Duration(days: 1),
  retry: RetryPolicy.none(),
);

void main() {
  /// Starts a read that never fails the test on its own.
  ReadHandle<int> read(
    Harness h,
    FakeSource<int> source,
    Object key, {
    RequestPriority priority = RequestPriority.normal,
    String? group,
  }) => h.client.start(
    query(source, key: [key], group: group),
    priority: priority,
  );

  /// Which keys were requested, in order.
  (FakeSource<int>, List<String>, DataQuery<int> Function(String)) traced() {
    final source = FakeSource<int>();
    final order = <String>[];
    return (
      source,
      order,
      (key) => DataQuery(
        key: QueryKey([key]),
        fetcher: (context) {
          order.add(key);
          return source.fetch(context);
        },
      ),
    );
  }

  test('overall and group limits hold', () async {
    final h = Harness(policy: _patient);
    final source = FakeSource<int>();
    for (var i = 0; i < 10; i++) {
      read(h, source, 'a$i', group: 'one.example');
    }
    await settle();
    expect(source.openCalls, 4);
    for (var i = 0; i < 10; i++) {
      read(h, source, 'b$i', group: 'two.example');
    }
    await settle();
    expect(source.openCalls, 6);
    for (var i = 0; i < 20; i++) {
      await source.succeed(i, i);
      expect(source.openCalls, lessThanOrEqualTo(6));
    }
    expect(source.calls, hasLength(20));
  });

  test('background work leaves room for the user', () async {
    final h = Harness(policy: _patient);
    final source = FakeSource<int>();
    for (var i = 0; i < 6; i++) {
      h.client.prefetch(query(source, key: ['p$i']));
    }
    await settle();
    expect(source.openCalls, 2);
    for (var i = 0; i < 4; i++) {
      read(h, source, i);
    }
    await settle();
    expect(source.openCalls, 6);
  });

  test('more important work goes first', () async {
    final h = Harness(policy: _patient, maxReads: 1);
    final (source, order, make) = traced();
    h.client.start(make('running'));
    await settle();
    h.client.prefetch(make('prefetch'));
    h.client.start(make('normal'));
    h.client.watch(make('visible')).listen((_) {});
    h.client.start(make('critical'), priority: RequestPriority.critical);
    for (var i = 0; i < 5; i++) {
      await settle();
      await source.succeed(i, i);
    }
    expect(order, ['running', 'critical', 'visible', 'normal', 'prefetch']);
  });

  test('a reader that joins a prefetch raises its priority', () async {
    final h = Harness(policy: _patient, maxReads: 3, maxBackground: 1);
    final (source, order, make) = traced();
    h.client.prefetch(make('first'));
    final second = h.client.prefetch(make('second'));
    await settle();
    expect(order, ['first']);
    final joined = h.client.fetch(make('second'));
    await settle();
    expect(order, ['first', 'second'], reason: 'no longer background work');
    await source.succeed(1, 5);
    expect(await joined, 5);
    expect(await second.outcome, PrefetchOutcome.loaded);
  });

  test('waiting raises priority, so nothing waits forever', () async {
    final h = Harness(policy: _patient, maxReads: 1);
    final (source, order, make) = traced();
    h.client.start(make('running'));
    await settle();
    h.client.prefetch(make('prefetch'));
    for (var i = 0; i < 30 && !order.contains('prefetch'); i++) {
      h.client.start(make('new$i'), priority: RequestPriority.critical);
      await h.advance(const Duration(seconds: 1));
      await source.succeed(i, i);
    }
    expect(order, contains('prefetch'));
    expect(order.length, lessThan(30));
  });

  test('a full queue drops a prefetch first, then refuses', () async {
    final h = Harness(policy: _patient, maxReads: 1, maxWaiting: 2);
    final source = FakeSource<int>();
    read(h, source, 'running');
    final prefetch = h.client.prefetch(query(source, key: ['prefetch']));
    final kept = read(h, source, 'kept');
    final last = read(h, source, 'last');
    expect(await prefetch.outcome, PrefetchOutcome.dropped);
    final refused = read(h, source, 'refused');
    await expectLater(refused.result, throwsA(isA<CapacityFailure>()));
    expect(
      await h.client.prefetch(query(source, key: ['late'])).outcome,
      PrefetchOutcome.dropped,
    );
    await settle();
    await source.succeed(0, 0);
    await source.succeed(1, 1);
    await source.succeed(2, 2);
    expect([await kept.result, await last.result], [1, 2]);
  });

  test('cancelled work that does not stop gives up its place later', () async {
    final h = Harness(policy: _patient, maxReads: 1);
    final source = FakeSource<int>();
    final stuck = read(h, source, 'stuck');
    await settle();
    stuck.cancel();
    read(h, source, 'next');
    await settle();
    expect(source.calls, hasLength(1), reason: 'the first one still runs');
    await h.advance(const Duration(seconds: 2));
    expect(source.calls, hasLength(2));

    // Work that stops frees its place at once.
    final polite = read(h, source, 'polite');
    await source.succeed(1, 1);
    polite.cancel();
    read(h, source, 'after');
    await source.fail(2, 'stopped');
    expect(source.calls, hasLength(4));
  });

  test('a waiting read can be cancelled without a call', () async {
    final h = Harness(policy: _patient, maxReads: 1);
    final source = FakeSource<int>();
    read(h, source, 'running');
    final waiting = read(h, source, 'waiting');
    await settle();
    waiting.cancel();
    await source.succeed(0, 0);
    expect(source.calls, hasLength(1));
  });

  test('prefetch reports each outcome', () async {
    final h = Harness(policy: _patient);
    final source = FakeSource<int>();
    final item = query(source);
    final failed = h.client.prefetch(item);
    await settle();
    await source.fail(0);
    expect(await failed.outcome, PrefetchOutcome.failed);

    final cancelled = h.client.prefetch(item);
    await settle();
    cancelled.cancel();
    expect(await cancelled.outcome, PrefetchOutcome.cancelled);
    expect(source.calls[1].isCancelled, isTrue);

    await h.load(source, item, 1);
    expect(await h.client.prefetch(item).outcome, PrefetchOutcome.alreadyFresh);
  });

  test('invalid limits are refused', () {
    for (final config in const [
      ClientConfig(maxConcurrentReads: 0),
      ClientConfig(maxBackgroundReads: 0),
      ClientConfig(maxReadsPerGroup: 0),
      ClientConfig(maxConcurrentMutations: 0),
      ClientConfig(maxWaiting: -1),
    ]) {
      expect(
        () => DataClient(config: config),
        throwsA(isA<ConfigurationFailure>()),
      );
    }
  });

  test('random load stays within every limit and always finishes', () async {
    for (var seed = 0; seed < 60; seed++) {
      final random = Random(seed);
      final h = Harness(policy: _patient, maxReads: 3, maxWaiting: 12);
      final source = FakeSource<int>();
      final results = <Future<void>>[];
      final handles = <ReadHandle<int>>[];
      for (var step = 0; step < 120; step++) {
        switch (random.nextInt(6)) {
          case 0 || 1 || 2:
            final priorities = RequestPriority.values;
            final handle = read(
              h,
              source,
              '$step',
              group: random.nextBool() ? 'g' : null,
              priority: priorities[random.nextInt(priorities.length)],
            );
            handles.add(handle);
            results.add(handle.result.then((_) {}, onError: (_) {}));
          case 3 when handles.isNotEmpty:
            handles.removeAt(random.nextInt(handles.length)).cancel();
          case 4:
            h.clock.advance(Duration(milliseconds: random.nextInt(3000)));
          default:
            final open = [
              for (final (i, call) in source.calls.indexed)
                if (!call.isFinished) i,
            ];
            if (open.isNotEmpty) {
              await source.succeed(open[random.nextInt(open.length)], 1);
            }
        }
        await settle();
        final needed = source.calls.where(
          (c) => !c.isFinished && !c.isCancelled,
        );
        expect(needed.length, lessThanOrEqualTo(3), reason: 'seed $seed');
      }
      for (var i = 0; i < source.calls.length; i++) {
        if (!source.calls[i].isFinished) await source.succeed(i, 1);
      }
      await Future.wait(results).timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('seed $seed: a read never finished'),
      );
      expect(h.client.stats.requests, 0, reason: 'seed $seed');
      await h.client.close();
    }
  });
}
