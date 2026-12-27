import 'dart:math';

import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// A sorted list on a server that can change between requests.
class Shelf {
  Shelf(int count) : items = [for (var i = 0; i < count; i++) i * 10];

  List<int> items;
  static const size = 5;
  final List<int?> requests = [];
  DataFailure? failure;
  int? failedCursor;

  /// Overrides the answer for a cursor.
  final Map<int?, DataPage<int, int>> fixed = {};

  /// The page after the item [cursor], which may be gone.
  Future<DataPage<int, int>> after(QueryContext context, int? cursor) async {
    requests.add(cursor);
    if (failure case final failure?) return Future.error(failure);
    if (cursor != null && cursor == failedCursor) return Future.error(offline);
    if (fixed[cursor] case final page?) return page;
    final rest = items.where((x) => cursor == null || x > cursor).toList();
    final page = rest.take(size).toList();
    return DataPage(
      items: page,
      next: rest.length > size ? page.last : null,
      previous: page.isNotEmpty && items.first < page.first ? page.first : null,
    );
  }

  Future<DataPage<int, int>> before(QueryContext context, int cursor) async {
    requests.add(-cursor);
    if (failure case final failure?) return Future.error(failure);
    final rest = items.where((x) => x < cursor).toList();
    final page = rest.skip(max(0, rest.length - size)).toList();
    return DataPage(
      items: page,
      next: page.lastOrNull,
      previous: rest.length > size ? page.first : null,
    );
  }

  InfiniteDataQuery<int, int> query({
    int maxPages = 10,
    bool prefetchNext = false,
    ValueCodec<DataPage<int, int>>? codec,
    String name = 'shelf',
    bool canGoBack = true,
  }) => InfiniteDataQuery(
    key: QueryKey([name]),
    fetchPage: after,
    fetchPrevious: canGoBack ? before : null,
    idOf: (item) => item,
    maxPages: maxPages,
    prefetchNext: prefetchNext,
    codec: codec,
    policy: const QueryPolicy(retry: RetryPolicy.none()),
  );
}

void main() {
  late Harness h;
  setUp(() => h = Harness());

  Pager<int, int> open(InfiniteDataQuery<int, int> query, {int? from}) {
    final pager = h.client.openPages(query, from: from);
    addTearDown(pager.close);
    return pager;
  }

  Future<void> next(Pager<int, int> pager, [int times = 1]) async {
    for (var i = 0; i < times; i++) {
      pager.loadNext();
      await settle();
    }
  }

  test('loads page after page until the end', () async {
    final shelf = Shelf(12);
    final pager = open(shelf.query());
    final seen = <PagedSnapshot<int>>[];
    pager.stream.listen(seen.add);
    expect(pager.snapshot.isLoading, isTrue);
    await settle();
    expect(pager.snapshot.items, shelf.items.take(5));
    expect(pager.snapshot.next.status, PageEdgeStatus.ready);
    expect(pager.snapshot.previous.status, PageEdgeStatus.end);
    pager
      ..loadNext()
      ..loadNext();
    expect(pager.snapshot.next.status, PageEdgeStatus.loading);
    await settle();
    await next(pager, 3);
    expect(pager.snapshot.items, shelf.items);
    expect(pager.snapshot.next, const PageEdge(PageEdgeStatus.end));
    expect(shelf.requests, [null, 40, 90]);
    expect(seen.last, pager.snapshot);
  });

  test('an empty list is a value', () async {
    final pager = open(Shelf(0).query());
    await settle();
    expect(pager.snapshot.hasValue, isTrue);
    expect(pager.snapshot.items, isEmpty);
    expect(pager.snapshot.next.status, PageEdgeStatus.end);
  });

  test('a failed page keeps the others and can be tried again', () async {
    final shelf = Shelf(12);
    final pager = open(shelf.query());
    await settle();
    shelf.failure = offline;
    await next(pager);
    expect(pager.snapshot.items, hasLength(5));
    expect(pager.snapshot.next, const PageEdge(PageEdgeStatus.failed, offline));
    expect(pager.snapshot.failure, isNull);
    shelf.failure = null;
    await next(pager);
    expect(pager.snapshot.items, hasLength(10));
    expect(shelf.requests, [null, 40, 40]);
  });

  test('a failed first page can be tried again', () async {
    final shelf = Shelf(3)..failure = offline;
    final pager = open(shelf.query());
    await settle();
    expect(pager.snapshot.hasValue, isFalse);
    expect(pager.snapshot.failure, offline);
    shelf.failure = null;
    await next(pager);
    expect(pager.snapshot.items, hasLength(3));
  });

  for (final canGoBack in [true, false]) {
    final how = canGoBack ? 'both ways' : 'forwards only';
    test('keeps a limited window and finds its way back, $how', () async {
      final shelf = Shelf(50);
      final pager = open(shelf.query(maxPages: 3, canGoBack: canGoBack));
      await settle();
      await next(pager, 6);
      expect(pager.snapshot.items, shelf.items.sublist(20, 35));
      expect(h.client.stats.queries, 3, reason: 'removed from memory');
      for (var i = 0; i < 4; i++) {
        expect(pager.snapshot.previous.status, PageEdgeStatus.ready);
        pager.loadPrevious();
        await settle();
      }
      expect(pager.snapshot.items, shelf.items.sublist(0, 15));
      expect(pager.snapshot.previous.status, PageEdgeStatus.end);
      expect(h.client.stats.queries, 3);
    });
  }

  test('can start in the middle and go both ways', () async {
    final shelf = Shelf(20);
    final pager = open(shelf.query(), from: 90);
    await settle();
    expect(pager.snapshot.items.first, 100);
    pager.loadPrevious();
    await settle();
    await next(pager);
    pager.loadPrevious();
    await settle();
    expect(pager.snapshot.items, shelf.items);
    expect(pager.snapshot.previous.status, PageEdgeStatus.end);
  });

  test('new items move the later pages without a gap', () async {
    final shelf = Shelf(20);
    final pager = open(shelf.query());
    await settle();
    await next(pager, 2);
    shelf.items = [1, 2, 3, ...shelf.items]..sort();
    // Only the first page notices. It now ends earlier.
    h.client.refresh(pager.query.pageForTest(null)).ignore();
    await settle();
    expect(pager.snapshot.items, shelf.items.take(pager.snapshot.items.length));
    expect(pager.snapshot.items, hasLength(15));
    expect(pager.snapshot.isRefreshing, isFalse);
  });

  test(
    'refresh loads every page once and shows the old ones meanwhile',
    () async {
      final shelf = Shelf(20);
      final pager = open(shelf.query());
      await settle();
      await next(pager, 2);
      shelf.requests.clear();
      final sizes = <int>{};
      pager.stream.listen((s) => sizes.add(s.items.length));
      await pager.refresh();
      expect(shelf.requests, [null, 40, 90]);
      expect(sizes, {15});
    },
  );

  test('a list that became shorter loses its last pages', () async {
    final shelf = Shelf(20);
    final pager = open(shelf.query());
    await settle();
    await next(pager, 3);
    shelf.items = shelf.items.sublist(0, 3);
    await pager.refresh();
    expect(pager.snapshot.items, shelf.items);
    expect(h.client.stats.watchers, 1);
  });

  test('a failed refresh keeps the list', () async {
    final shelf = Shelf(20);
    final pager = open(shelf.query());
    await settle();
    await next(pager);
    shelf.failure = offline;
    await pager.refresh();
    expect(pager.snapshot.items, hasLength(10));
    expect(pager.snapshot.failure, offline);
  });

  test('invalidating the key loads all pages again', () async {
    final shelf = Shelf(12);
    final pager = open(shelf.query());
    await settle();
    await next(pager);
    shelf.items = shelf.items.map((x) => x + 1).toList();
    h.client.invalidate(QueryKey(['shelf']), exact: false);
    await settle();
    expect(pager.snapshot.items, shelf.items.take(10));
  });

  group('servers that misbehave', () {
    test('an item on two pages is shown once', () async {
      final shelf = Shelf(0)
        ..fixed[null] = const DataPage(items: [1, 2, 3], next: 1)
        ..fixed[1] = const DataPage(items: [3, 2, 4]);
      final pager = open(shelf.query());
      await settle();
      await next(pager);
      expect(pager.snapshot.items, [1, 2, 3, 4]);
    });

    test('a circle of pages ends', () async {
      final shelf = Shelf(0)
        ..fixed[null] = const DataPage(items: [1], next: 1)
        ..fixed[1] = const DataPage(items: [2], next: 2)
        ..fixed[2] = const DataPage(items: [3], next: 1);
      final pager = open(shelf.query());
      await settle();
      await next(pager, 5);
      expect(pager.snapshot.items, [1, 2, 3]);
      expect(pager.snapshot.next.status, PageEdgeStatus.end);
      expect(pager.snapshot.next.failure, isA<DataFormatFailure>());
      expect(shelf.requests, [null, 1, 2]);
      expect(pager.pageCount, 3);
    });

    test('pages that bring nothing new end the list', () async {
      final shelf = Shelf(0);
      for (var i = 0; i < 10; i++) {
        shelf.fixed[i == 0 ? null : i] = DataPage(
          items: const [1, 2],
          next: i + 1,
        );
      }
      final pager = open(shelf.query());
      await settle();
      await next(pager, 9);
      expect(shelf.requests, hasLength(4));
      expect(pager.snapshot.next.status, PageEdgeStatus.end);
    });

    test('one empty page in between is fine', () async {
      final shelf = Shelf(0)
        ..fixed[null] = const DataPage(items: [1], next: 1)
        ..fixed[1] = const DataPage(items: [], next: 2)
        ..fixed[2] = const DataPage(items: [2]);
      final pager = open(shelf.query());
      await settle();
      await next(pager, 2);
      expect(pager.snapshot.items, [1, 2]);
    });
  });

  test('loads one page ahead, and drops it when going back', () async {
    final shelf = Shelf(30);
    final pager = open(shelf.query(prefetchNext: true));
    await settle();
    expect(shelf.requests, [null, 40]);
    await next(pager);
    expect(pager.snapshot.items, hasLength(10));
    expect(shelf.requests, [null, 40, 90]);
  });

  test('a failed early load is not repeated until it is needed', () async {
    final shelf = Shelf(30)..failedCursor = 40;
    final pager = open(shelf.query(prefetchNext: true));
    await settle();
    for (var i = 0; i < 3; i++) {
      h.client.invalidate(QueryKey(['shelf', 'after', null]));
      await settle();
    }
    expect(shelf.requests.where((cursor) => cursor == 40), hasLength(1));
    shelf.failedCursor = null;
    await next(pager);
    expect(pager.snapshot.items, hasLength(10));
  });

  test('two lists share their pages', () async {
    final shelf = Shelf(12);
    final one = open(shelf.query());
    final two = open(shelf.query());
    await settle();
    expect(shelf.requests, [null]);
    one.close();
    await next(two);
    expect(two.snapshot.items, hasLength(10));
  });

  test('another user gets an empty list and the pager ends', () async {
    final pager = open(Shelf(12).query());
    final seen = <PagedSnapshot<int>>[];
    var ended = false;
    pager.stream.listen(seen.add, onDone: () => ended = true);
    await settle();
    await next(pager);
    final events = seen.length;
    await h.client.changeScope(bob);
    await settle();
    expect(seen.skip(events).single.items, isEmpty);
    expect(seen.last.failure, isA<ScopeChangedFailure>());
    expect((ended, pager.isClosed), (true, true));
    pager
      ..loadNext()
      ..restart()
      ..loadPrevious();
    await pager.refresh();
    expect(h.client.stats.toString(), Harness.empty);
  });

  test('a late page does not enter a list with another filter', () async {
    final source = FakeSource<DataPage<int, int>>();
    InfiniteDataQuery<int, int> search(String text) => InfiniteDataQuery(
      key: QueryKey(['search', text]),
      fetchPage: (context, _) => source.fetch(context),
      idOf: (item) => item,
    );
    final old = open(search('a'));
    await settle();
    old.close();
    final current = open(search('ab'));
    await settle();
    expect(source.calls[0].isCancelled, isTrue);
    await source.succeed(1, const DataPage(items: [2]));
    await source.succeed(0, const DataPage(items: [1]));
    expect(current.snapshot.items, [2]);
  });

  test('paused, it does not report or poll, then catches up', () async {
    final shelf = Shelf(12);
    final pager = open(shelf.query());
    await settle();
    final seen = <PagedSnapshot<int>>[];
    pager.stream.listen(seen.add);
    await settle();
    pager.pause();
    shelf.items = [5];
    h.client.invalidate(QueryKey(['shelf']), exact: false);
    await settle();
    expect(seen, hasLength(1));
    pager.resume();
    await settle();
    expect(seen.last.items, [5]);
  });

  test('saved pages show without a connection', () async {
    final store = MemoryCacheStore();
    final codec = DataPage.jsonCodec<int, int>(
      schema: 'shelf',
      toJson: (item) => item,
      fromJson: (json) => json! as int,
    );
    final shelf = Shelf(12);
    final clock = FakeClock();
    h = Harness(store: store, clock: clock);
    final pager = open(shelf.query(codec: codec));
    await settle();
    await next(pager);
    await h.client.close();
    clock.advance(const Duration(minutes: 1));
    shelf.failure = offline;
    h = Harness(store: store, clock: clock);
    final again = open(shelf.query(codec: codec));
    await settle();
    await next(again);
    expect(again.snapshot.items, shelf.items.take(10));
    expect(again.snapshot.failure, offline);
  });

  test('random changes always end as the server has it', () async {
    for (var seed = 0; seed < 150; seed++) {
      final random = Random(seed);
      final shelf = Shelf(40);
      final harness = Harness();
      final pager = harness.client.openPages(
        shelf.query(maxPages: 4, prefetchNext: random.nextBool()),
        from: random.nextBool() ? null : random.nextInt(400),
      );
      for (var step = 0; step < 40; step++) {
        switch (random.nextInt(8)) {
          case 0 || 1:
            pager.loadNext();
          case 2:
            pager.loadPrevious();
          case 3:
            shelf.items = ({...shelf.items, random.nextInt(400)}.toList())
              ..sort();
          case 4:
            if (shelf.items.length > 1) {
              shelf.items = [...shelf.items]
                ..removeAt(random.nextInt(shelf.items.length));
            }
          case 5:
            harness.client.invalidate(QueryKey(['shelf']), exact: false);
          case 6:
            pager.refresh().ignore();
          case 7:
            shelf.failure = random.nextBool() ? offline : null;
        }
        if (random.nextBool()) await settle();
        final items = pager.snapshot.items;
        expect(items.toSet().length, items.length, reason: 'seed $seed');
      }
      shelf.failure = null;
      pager.resume();
      await settle();
      // The first refresh can end at a page that was not loaded yet.
      for (var i = 0; i < 2; i++) {
        await pager.refresh();
        await settle();
      }
      final items = pager.snapshot.items;
      final start = items.isEmpty ? 0 : shelf.items.indexOf(items.first);
      expect(
        items,
        shelf.items.sublist(start, start + items.length),
        reason: 'seed $seed: a gap, or an item that is gone',
      );
      expect(harness.client.stats.watchers, lessThanOrEqualTo(4));
      if (items.isNotEmpty &&
          pager.snapshot.next.status == PageEdgeStatus.end) {
        expect(items.lastOrNull, shelf.items.last, reason: 'seed $seed');
      }
      await harness.client.close();
      expect(harness.clock.activeTimers, 0);
    }
  });
}

extension on InfiniteDataQuery<int, int> {
  DataQuery<DataPage<int, int>> pageForTest(int? cursor) => DataQuery(
    key: key.append(['after', cursor]),
    fetcher: (context) => fetchPage(context, cursor),
  );
}
