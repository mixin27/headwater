import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late Harness h;
  late FakeSource<int> source;
  late DataQuery<int> item;

  setUp(() {
    h = Harness(policy: const QueryPolicy(retry: RetryPolicy.none()));
    source = FakeSource();
    item = query(source, tags: {'items'});
  });

  group('polling', () {
    const every = Duration(seconds: 5);

    test('counts from the end of each request, one at a time', () async {
      final subscription = h.client
          .watch(item, pollInterval: every)
          .listen((_) {});
      await settle();
      await h.advance(const Duration(seconds: 12));
      expect(source.calls, hasLength(1), reason: 'the first is still open');
      await source.succeed(0, 0);
      await h.advance(every - const Duration(milliseconds: 1));
      expect(source.calls, hasLength(1));
      await h.advance(const Duration(milliseconds: 1));
      expect(source.calls, hasLength(2));
      await source.fail(1);
      await h.advance(every);
      expect(source.calls, hasLength(3), reason: 'a failure does not stop it');
      await source.succeed(2, 2);
      await subscription.cancel();
      await h.advance(const Duration(minutes: 1));
      expect(source.calls, hasLength(3));
    });

    test('stops while paused and does not catch up in a burst', () async {
      final subscription = h.client
          .watch(item, pollInterval: every)
          .listen((_) {});
      await settle();
      await source.succeed(0, 0);
      subscription.pause();
      await h.advance(const Duration(minutes: 1));
      expect(source.calls, hasLength(1));
      subscription.resume();
      await h.advance(Duration.zero);
      expect(source.calls, hasLength(2));
      await source.succeed(1, 1);
      await subscription.cancel();
    });

    test('uses the shortest interval of the listeners', () async {
      final slow = h.client
          .watch(item, pollInterval: const Duration(seconds: 20))
          .listen((_) {});
      final fast = h.client.watch(item, pollInterval: every).listen((_) {});
      await settle();
      await source.succeed(0, 0);
      await h.advance(every);
      await source.succeed(1, 1);
      await fast.cancel();
      await h.advance(every);
      expect(source.calls, hasLength(2));
      await h.advance(const Duration(seconds: 15));
      expect(source.calls, hasLength(3));
      await slow.cancel();
    });

    test('stops once access is denied', () async {
      final subscription = h.client
          .watch(item, pollInterval: every)
          .listen((_) {});
      await settle();
      await source.fail(0, const AccessFailure(AccessProblem.forbidden));
      await h.advance(const Duration(minutes: 1));
      expect(source.calls, hasLength(1));
      await subscription.cancel();
    });

    test('refuses intervals that would flood a server', () {
      expect(
        () => h.client.watch(item, pollInterval: Duration.zero),
        throwsA(isA<ConfigurationFailure>()),
      );
      expect(
        h.client.watch(item, mode: ReadMode.cacheOnly, pollInterval: every),
        emitsError(isA<ConfigurationFailure>()),
      );
    });
  });

  group('revalidate', () {
    test('reloads watched data that is stale or failed, once', () async {
      final fresh = query(source, key: ['fresh']);
      final failed = query(source, key: ['failed']);
      final unused = query(source, key: ['unused']);
      await h.load(source, item, 0);
      await h.load(source, unused, 0);
      await h.advance(const Duration(seconds: 31));
      await h.load(source, fresh, 0);
      final subscriptions = [
        h.client.watch(fresh).listen((_) {}),
        h.client.watch(failed).listen((_) {}),
        h.client.watch(item).listen((_) {}),
      ];
      await settle();
      await source.fail(3);
      await source.fail(4);
      final before = source.calls.length;
      for (var i = 0; i < 5; i++) {
        h.client.revalidate();
      }
      await settle();
      expect(source.calls, hasLength(before), reason: 'spread over a second');
      await h.advance(const Duration(seconds: 1));
      expect(source.calls, hasLength(before + 2));
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    });

    test('sends waiting retries now', () async {
      final patient = query(
        source,
        policy: const QueryPolicy(
          retry: RetryPolicy(
            baseDelay: Duration(seconds: 20),
            maxDelay: Duration(seconds: 20),
          ),
        ),
      );
      final read = h.client.fetch(patient);
      await settle();
      await source.fail(0, offline);
      h.client.revalidate();
      await settle();
      expect(source.calls, hasLength(2));
      await source.succeed(1, 1);
      expect(await read, 1);
    });
  });

  test('tags reach every query that has one', () async {
    final both = query(source, key: ['both'], tags: {'items', 'shop'});
    final none = query(source, key: ['none']);
    for (final q in [item, both, none]) {
      await h.load(source, q, 1);
    }
    bool stale(DataQuery<int> q) => h.client.peek(q).isStale;
    h.client.invalidateTags({'shop'});
    expect([stale(item), stale(both), stale(none)], [false, true, false]);
    h.client.invalidateTags({'items', 'other'});
    expect([stale(item), stale(both), stale(none)], [true, true, false]);
  });

  test('tags stay when a later query leaves them out', () async {
    await h.load(source, item, 1);
    await h.client.fetch(query(source));
    h.client.invalidateTags({'items'});
    expect(h.client.peek(item).isStale, isTrue);
  });

  group('watchDependent', () {
    late FakeSource<String> shops;
    late DataQuery<String> shop;
    late List<DataSnapshot<int>> seen;

    DataQuery<int>? products(String shop) =>
        shop == 'none' ? null : query(source, key: ['products', shop]);

    setUp(() {
      shops = FakeSource();
      shop = query(shops, key: ['shop']);
      seen = [];
    });

    test('loads the child after the parent and follows changes', () async {
      final subscription = h.client
          .watchDependent(shop, products)
          .listen(seen.add);
      await settle();
      expect(seen.single.isLoading, isTrue);
      expect(source.calls, isEmpty);
      await shops.succeed(0, 'a');
      expect(source.calls, hasLength(1));

      // The parent changes while the first child still loads.
      await h.load(shops, shop, 'b');
      expect(source.calls, hasLength(2));
      expect(source.calls[0].isCancelled, isTrue);
      await source.succeed(1, 2);
      await source.succeed(0, 1);
      expect(seen.last.valueOrNull, 2);

      await h.load(shops, shop, 'b');
      expect(source.calls, hasLength(2), reason: 'same child');
      await h.load(shops, shop, 'none');
      expect(seen.last.hasValue, isFalse);
      expect(seen.last.activity, FetchActivity.idle);
      await subscription.cancel();
      expect(h.client.stats.watchers, 0);
    });

    test('reports a parent failure', () async {
      final subscription = h.client
          .watchDependent(shop, products)
          .listen(seen.add);
      await settle();
      await shops.fail(0);
      expect(seen.last.failure, isA<FetchFailure>());
      await subscription.cancel();
    });

    test('ends when the scope changes or the client closes', () async {
      for (final end in [
        () => h.client.changeScope(bob),
        () => h.client.close(),
      ]) {
        var done = false;
        final start = shops.calls.length;
        h.client
            .watchDependent(shop, products)
            .listen(seen.add, onDone: () => done = true);
        await settle();
        await shops.succeed(start, 'a');
        await end();
        await settle();
        expect(done, isTrue);
      }
    });
  });

  group('a fetcher that reads other queries', () {
    test('does not hold back the requests it waits for', () async {
      final small = Harness(maxReads: 1);
      final parent = query(source, key: ['parent']);
      final children = [
        for (var i = 0; i < 3; i++)
          small.client.fetch(
            DataQuery<int>(
              key: QueryKey(['child', i]),
              fetcher: (_) async => await small.client.fetch(parent) + i,
            ),
          ),
      ];
      await settle();
      expect(source.calls, hasLength(1));
      await source.succeed(0, 10);
      expect(await Future.wait(children), [10, 11, 12]);
    });

    test('is told about a cycle', () async {
      late DataQuery<int> a, b, c;
      a = DataQuery(key: QueryKey(['a']), fetcher: (_) => h.client.fetch(b));
      b = DataQuery(key: QueryKey(['b']), fetcher: (_) => h.client.fetch(c));
      c = DataQuery(key: QueryKey(['c']), fetcher: (_) => h.client.fetch(a));
      final cycle = throwsA(isA<ConfigurationFailure>());
      await expectLater(h.client.fetch(a), cycle);
      // Started apart, so that each joins a request that already runs.
      await Future.wait([
        for (final q in [a, b, c]) expectLater(h.client.fetch(q), cycle),
      ]);
      final self = DataQuery<int>(
        key: QueryKey(['self']),
        fetcher: (_) =>
            h.client.fetchOnce(key: QueryKey(['self']), fetcher: (_) => 1),
      );
      await expectLater(h.client.fetch(self), cycle);
    });
  });

  group('batches', () {
    late List<List<int>> batches;
    late QueryBatch<int, String> names;

    setUp(() {
      batches = [];
      names = QueryBatch(
        maxSize: 3,
        load: (context, ids) {
          batches.add(ids);
          return {
            for (final id in ids)
              if (id == 13)
                id: const BatchItem.failure(RejectedFailure(statusCode: 404))
              else if (id != 99)
                id: BatchItem.value('name $id'),
          };
        },
      );
    });

    DataQuery<String> name(int id, [Object? variant]) =>
        names.query(QueryKey(['name', id, variant]), id);

    test('combine reads and split at the size limit', () async {
      final reads = [for (var i = 0; i < 4; i++) h.client.fetch(name(i))];
      reads.add(h.client.fetch(name(3, 'same item, other key')));
      await h.advance(names.window);
      expect(batches, [
        [0, 1, 2],
        [3],
      ]);
      expect(await Future.wait(reads), [
        'name 0',
        'name 1',
        'name 2',
        'name 3',
        'name 3',
      ]);
      await h.client.fetch(name(1));
      await h.advance(names.window);
      expect(batches, hasLength(2), reason: 'each item is cached');
    });

    test('a failed or missing item does not affect the others', () async {
      final good = h.client.fetch(name(1));
      final bad = expectLater(
        h.client.fetch(name(13)),
        throwsA(isA<RejectedFailure>()),
      );
      final missing = expectLater(
        h.client.fetch(name(99)),
        throwsA(isA<RejectedFailure>()),
      );
      await h.advance(names.window);
      expect(await good, 'name 1');
      await bad;
      await missing;
    });

    test('take one place however many items they hold', () async {
      final many = QueryBatch<int, int>(
        load: (_, ids) => {for (final id in ids) id: BatchItem.value(id)},
      );
      final small = Harness(maxReads: 1);
      final reads = [
        for (var i = 0; i < 20; i++)
          small.client.fetch(many.query(QueryKey([i]), i)),
      ];
      await small.advance(many.window);
      expect(await Future.wait(reads), hasLength(20));
    });

    test('drop cancelled items, and stop when none are left', () async {
      final first = h.client.start(name(1));
      final second = h.client.start(name(2));
      await settle();
      first.cancel();
      await h.advance(names.window);
      expect(batches, [
        [2],
      ]);
      expect(await second.result, 'name 2');

      h.client.start(name(5)).cancel();
      await h.advance(names.window);
      expect(batches, hasLength(1));
    });

    test('never mix scopes', () async {
      final scopes = <String>[];
      final mixed = QueryBatch<int, int>(
        load: (context, ids) {
          scopes.add('${context.scope.principal} $ids');
          return {for (final id in ids) id: BatchItem.value(id)};
        },
      );
      h.client.start(mixed.query(QueryKey([1]), 1));
      await settle();
      await h.client.changeScope(bob);
      final read = h.client.fetch(mixed.query(QueryKey([2]), 2));
      await h.advance(mixed.window);
      expect(await read, 2);
      expect(scopes, ['bob [2]']);
    });

    test('retry only the items that failed for now', () async {
      var tries = 0;
      final flaky = QueryBatch<int, int>(
        load: (_, ids) {
          batches.add(ids);
          tries++;
          return {
            for (final id in ids)
              id: id == 2 && tries == 1
                  ? const BatchItem.failure(unavailable)
                  : BatchItem.value(id),
          };
        },
      );
      final patient = Harness();
      final reads = [
        for (final id in [1, 2])
          patient.client.fetch(flaky.query(QueryKey([id]), id)),
      ];
      await patient.advance(flaky.window);
      await patient.advance(const Duration(seconds: 1));
      await patient.advance(flaky.window);
      expect(await Future.wait(reads), [1, 2]);
      expect(batches, [
        [1, 2],
        [2],
      ]);
    });
  });
}
