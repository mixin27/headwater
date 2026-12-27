import 'dart:async';

import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _policy = QueryPolicy(
  staleTime: Duration(seconds: 10),
  maxAge: Duration(minutes: 1),
  retry: RetryPolicy.none(),
);

void main() {
  group('the cause of a request', () {
    late Harness h;
    late FakeSource<int> source;
    late DataQuery<int> numbers;
    setUp(() {
      h = Harness(policy: _policy);
      source = FakeSource<int>();
      numbers = DataQuery(
        key: QueryKey(['numbers']),
        fetcher: source.fetch,
        label: 'numbers',
      );
    });

    DataCause? last() => h.observer.events
        .lastWhere((event) => event.kind == DataEventKind.fetchStarted)
        .cause;

    test('is a missing, old or outdated value', () async {
      final first = h.client.fetch(numbers);
      await settle();
      expect(last(), DataCause.missing);
      await source.succeed(0, 1);
      await first;

      h.clock.advance(const Duration(seconds: 11));
      await h.client.fetch(numbers);
      await settle();
      expect(last(), DataCause.stale);
      await source.succeed(1, 2);

      h.client.invalidate(numbers.key);
      await h.client.fetch(numbers);
      await settle();
      expect(last(), DataCause.invalidated);
      await source.succeed(2, 3);
    });

    test('is a wish for the current value', () async {
      await h.load(source, numbers, 1);
      expect(last(), DataCause.missing);
      await h.load(source, numbers, 2);
      expect(last(), DataCause.requested);
      h.client.fetch(numbers, mode: ReadMode.noStore).ignore();
      await settle();
      expect(last(), DataCause.uncached);
      await source.succeed(2, 3);
    });

    test('is work ahead of time', () async {
      h.client.prefetch(numbers);
      await settle();
      expect(last(), DataCause.prefetch);
      await source.succeed(0, 1);
    });

    test('is a poll, the end of an age, or a reconnect', () async {
      final poll = h.client
          .watch(numbers, pollInterval: const Duration(seconds: 5))
          .listen((_) {});
      await settle();
      await source.succeed(0, 1);
      await h.advance(const Duration(seconds: 5));
      expect(last(), DataCause.poll);
      await source.succeed(1, 1);
      await poll.cancel();

      final watch = h.client.watch(numbers).listen((_) {});
      await h.advance(const Duration(seconds: 10));
      await h.advance(const Duration(seconds: 50));
      expect(last(), DataCause.expired);
      await source.fail(2, offline);
      h.client.revalidate();
      await h.advance(const Duration(seconds: 1));
      expect(last(), DataCause.reconnected);
      await source.succeed(3, 1);
      await watch.cancel();
    });
  });

  test('the events of one request belong together', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final child = query(source, key: ['child']);
    final parent = DataQuery<int>(
      key: QueryKey(['parent']),
      fetcher: (_) => h.client.fetch(child),
    );
    final result = h.client.fetch(parent);
    await settle();
    await source.fail(0, unavailable);
    await h.advance(const Duration(seconds: 5));
    await source.succeed(1, 7);
    expect(await result, 7);
    await settle();

    final starts = [
      for (final event in h.observer.events)
        if (event.kind == DataEventKind.fetchStarted) event,
    ];
    expect(starts, hasLength(2));
    expect(starts[1].parent, starts[0].trace);
    expect(starts[0].parent, isNull);
    expect(starts[0].query, isNot(starts[1].query));
    final own = [
      for (final event in h.observer.events)
        if (event.trace == starts[1].trace)
          (event.kind, event.attempt, event.reason),
    ];
    expect(own, [
      (DataEventKind.fetchStarted, null, null),
      (DataEventKind.fetchSent, 1, null),
      (DataEventKind.fetchRetryScheduled, 1, 'server'),
      (DataEventKind.fetchSent, 2, null),
      (DataEventKind.fetchSucceeded, 2, null),
    ]);
  });

  test('a poll does not belong to the request that began it', () async {
    final h = Harness();
    final source = FakeSource<int>();
    StreamSubscription<Object?>? watch;
    final parent = DataQuery<int>(
      key: QueryKey(['parent']),
      fetcher: (_) {
        watch = h.client
            .watch(
              query(source, key: ['child']),
              pollInterval: const Duration(seconds: 5),
            )
            .listen(null);
        return 1;
      },
    );
    // The value is there, so the timer starts within the request.
    await h.load(source, query(source, key: ['child']), 1);
    await h.client.fetch(parent);
    await h.advance(const Duration(seconds: 5));
    final last = h.observer.events.lastWhere(
      (event) => event.kind == DataEventKind.fetchStarted,
    );
    expect(last.cause, DataCause.poll);
    expect(last.parent, isNull);
    await source.succeed(1, 1);
    await watch!.cancel();
  });

  test('a prefetch that looks on disk first is still a prefetch', () async {
    final h = Harness(store: MemoryCacheStore());
    final source = FakeSource<int>();
    h.client.prefetch(
      query(
        source,
        codec: JsonValueCodec(
          schema: 'number',
          toJson: (value) => value,
          fromJson: (json) => json! as int,
        ),
      ),
    );
    await settle();
    final start = h.observer.events.singleWhere(
      (event) => event.kind == DataEventKind.fetchStarted,
    );
    expect(start.cause, DataCause.prefetch);
    await source.succeed(0, 1);
  });

  test('a sent request says how long it waited for its turn', () async {
    final h = Harness(maxReads: 1);
    final source = FakeSource<int>();
    h.clock.advance(const Duration(minutes: 1));
    h.client.fetch(query(source, key: ['a'])).ignore();
    h.client.fetch(query(source, key: ['b'])).ignore();
    await h.advance(const Duration(seconds: 2));
    await source.succeed(0, 1);
    final sent = h.observer.events.where(
      (event) => event.kind == DataEventKind.fetchSent,
    );
    expect(sent.map((event) => event.duration), [
      Duration.zero,
      const Duration(seconds: 2),
    ]);
    await source.succeed(1, 1);
  });

  test('a write that failed says why', () async {
    final h = Harness();
    final write = DataMutation<int, void>(
      send: (_, _) => throw const RejectedFailure(code: 'secret'),
    );
    await h.client.mutate(write, 1).outcome;
    await settle();
    expect(h.observer.events.last.kind, DataEventKind.mutationRejected);
    expect(h.observer.events.last.reason, 'rejected');
  });

  group('inspect', () {
    Future<Inspection> part(DataClient client, String name) async =>
        (await client.inspect()).singleWhere((part) => part.name == name);

    test('describes queries and requests', () async {
      final h = Harness();
      final source = FakeSource<int>();
      final a = DataQuery<int>(
        key: QueryKey(['a']),
        fetcher: source.fetch,
        label: 'first',
      );
      await h.load(source, a, 1);
      h.client.fetch(query(source, key: ['b'])).ignore();
      final answer = Completer<int>();
      final outcome = h.client
          .mutate(DataMutation<int, int>(send: (_, _) => answer.future), 1)
          .outcome;
      await h.advance(const Duration(seconds: 3));

      final queries = await part(h.client, 'queries');
      expect(queries.facts, {'inMemory': 2, 'unused': 1, 'maxUnused': 256});
      expect(queries.items.first, {
        'query': 1,
        'label': 'first',
        'type': 'int',
        'freshness': 'fresh',
        'state': 'unused',
        'source': 'network',
        'ageMs': 3000,
        'watchers': 0,
        'reads': 0,
        'uses': 1,
        'edits': 0,
      });
      expect(queries.items.last['state'], 'loading');
      expect(queries.items.last['reads'], 1);
      final requests = await part(h.client, 'requests');
      expect(requests.facts['readsRunning'], 1);
      expect(requests.facts['writesRunning'], 1);
      expect(
        [for (final item in requests.items) (item['kind'], item['state'])],
        [('read', 'sent'), ('write', 'sent')],
      );
      await source.succeed(1, 1);
      answer.complete(1);
      await outcome;
    });

    test(
      'includes connected parts, and one that fails hides nothing',
      () async {
        final h = Harness();
        h.client
          ..attach(_Part(() => throw StateError('broken')))
          ..attach(_Part(() => const Inspection('mine', facts: {'things': 2})));
        final parts = await h.client.inspect();
        expect(parts.map((part) => part.name), [
          'queries',
          'requests',
          'limits',
          'mine',
        ]);
      },
    );
  });

  group('memory', () {
    Future<List<String>> kept(Harness h, List<DataQuery<int>> queries) async =>
        [
          for (final query in queries)
            if (h.client.peek(query).hasValue) '${query.label}',
        ];

    DataQuery<int> make(FakeSource<int> source, String name) =>
        DataQuery(key: QueryKey([name]), fetcher: source.fetch, label: name);

    test('is released on request, except for what is in use', () async {
      final h = Harness();
      final source = FakeSource<int>();
      final all = [
        for (final name in ['a', 'b', 'c']) make(source, name),
      ];
      for (final query in all) {
        await h.load(source, query, 1);
      }
      final watch = h.client.watch(all[1]).listen((_) {});
      h.client.releaseMemory();
      expect(await kept(h, all), ['b']);
      await settle();
      expect(
        h.observer.events
            .where((event) => event.kind == DataEventKind.evicted)
            .map((event) => event.reason),
        ['memory', 'memory'],
      );
      await watch.cancel();
    });

    for (final (policy, expected) in [
      (EvictionPolicy.leastRecent, ['x2', 'x3', 'x4']),
      (EvictionPolicy.leastUsed, ['popular', 'x3', 'x4']),
    ]) {
      test('keeps the right values with ${policy.name}', () async {
        final h = Harness(maxInactive: 3, eviction: policy);
        final source = FakeSource<int>();
        final popular = make(source, 'popular');
        await h.load(source, popular, 1);
        for (var i = 0; i < 5; i++) {
          await h.client.fetch(popular);
        }
        final others = [for (var i = 0; i < 5; i++) make(source, 'x$i')];
        for (final query in others) {
          await h.load(source, query, 1);
        }
        expect(await kept(h, [popular, ...others]), expected);
      });
    }

    test('popularity fades when nobody comes back', () async {
      final h = Harness(maxInactive: 3, eviction: EvictionPolicy.leastUsed);
      final source = FakeSource<int>();
      final popular = make(source, 'popular');
      await h.load(source, popular, 1);
      for (var i = 0; i < 3000; i++) {
        await h.client.fetch(popular);
      }
      for (var i = 0; i < 18; i++) {
        await h.load(source, make(source, 'x$i'), 1);
      }
      expect(await kept(h, [popular]), isEmpty);
    });
  });
}

final class _Part implements ClientExtension, Inspectable {
  _Part(this._inspect);

  final Inspection Function() _inspect;

  @override
  FutureOr<Inspection> inspect() => _inspect();

  @override
  void clientClosed() {}

  @override
  void revalidate(Duration delay) {}

  @override
  void scopeChanged() {}
}
