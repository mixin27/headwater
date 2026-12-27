import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:headwater_entities/headwater_entities.dart';
import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:headwater_testing/headwater_testing.dart';

typedef Row = ({int id, int price});

final rows = EntityType<Row>('row', id: (row) => row.id);

void main() {
  late FakeClock clock;
  late EntityStore records;
  late DataClient client;
  late int count;
  late int requests;
  late List<int> builds;

  setUp(() {
    clock = FakeClock();
    records = EntityStore();
    count = 1000;
    requests = 0;
    builds = [];
    client = DataClient(
      config: ClientConfig(clock: clock, entities: records),
    );
  });
  tearDown(() async {
    await client.close();
    expect(clock.activeTimers, 0);
    expect(records.length, 0);
  });

  InfiniteDataQuery<Row, int> query([String filter = '']) => InfiniteDataQuery(
    key: QueryKey(['rows', filter]),
    fetchPage: (_, cursor) {
      requests++;
      final start = cursor ?? 0;
      final end = start + 20 > count ? count : start + 20;
      return DataPage(
        items: [for (var i = start; i < end; i++) (id: i, price: 1)],
        next: end < count ? end : null,
      );
    },
    idOf: (row) => row.id,
    entities: rows.list,
    maxPages: 4,
  );

  /// Heights differ, so that positions cannot be guessed.
  Widget row(BuildContext context, Row row) {
    builds.add(row.id);
    return SizedBox(
      height: 40.0 + row.id % 7 * 10,
      child: Text('${row.id}: ${row.price}'),
    );
  }

  Widget app({
    String filter = '',
    int? from,
    Widget Function(BuildContext, Row)? itemBuilder,
  }) => Directionality(
    textDirection: TextDirection.ltr,
    child: DataClientScope.value(
      client: client,
      child: PagedBuilder(
        query: query(filter),
        from: from,
        builder: (context, snapshot, pager) => snapshot.hasValue
            ? PagedListView(
                pager: pager,
                snapshot: snapshot,
                itemBuilder: itemBuilder ?? row,
                edgeBuilder: (_, edge, {required isStart}) =>
                    Text('${isStart ? 'start' : 'end'} ${edge.status.name}'),
              )
            : const Text('loading'),
      ),
    ),
  );

  Future<void> pump(WidgetTester tester, [int times = 6]) async {
    for (var i = 0; i < times; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Map<int, double> visible(WidgetTester tester) => {
    for (final element in find.textContaining(':').evaluate())
      int.parse((element.widget as Text).data!.split(':').first): tester
          .getTopLeft(find.byWidget(element.widget))
          .dy,
  };

  testWidgets('loads more while scrolling, both ways, without jumps', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    expect(find.text('loading'), findsOneWidget);
    await pump(tester);
    var expected = 0.0;
    Future<void> drag(double by) async {
      final before = visible(tester);
      await tester.drag(
        find.byType(CustomScrollView),
        Offset(0, by),
        touchSlopY: 0,
      );
      await pump(tester);
      final after = visible(tester);
      final shared = before.keys.where(after.containsKey);
      expect(shared, isNotEmpty, reason: '$expected $before $after');
      for (final id in shared) {
        expect(after[id]! - before[id]!, moreOrLessEquals(by, epsilon: 0.01));
      }
      expected += by;
      // Neighbors stay neighbors.
      final ids = after.keys.toList()..sort();
      expect(ids.last - ids.first, ids.length - 1);
    }

    for (var i = 0; i < 60; i++) {
      await drag(-300);
      expect(records.length, lessThanOrEqualTo(80));
    }
    expect(visible(tester).keys, isNot(contains(0)));
    for (var i = 0; i < 60; i++) {
      await drag(300);
    }
    expect(expected, 0);
    expect(visible(tester)[0], moreOrLessEquals(0, epsilon: 0.01));
  });

  testWidgets('a fling goes on while pages change', (tester) async {
    await tester.pumpWidget(app());
    await pump(tester);
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, -500),
      8000,
    );
    var last = visible(tester);
    var moved = 0.0;
    var frames = 0;
    var lastStep = 0.0;
    while (tester.binding.hasScheduledFrame && frames++ < 600) {
      await tester.pump(const Duration(milliseconds: 16));
      final now = visible(tester);
      final shared = now.keys.where(last.containsKey);
      expect(shared, isNotEmpty, reason: 'jumped in frame $frames');
      final step = now[shared.first]! - last[shared.first]!;
      expect(step, inInclusiveRange(-200, 0.01), reason: 'frame $frames');
      if (lastStep < -20) {
        expect(step, lessThan(lastStep / 2), reason: 'stopped in $frames');
      }
      lastStep = step;
      moved -= step;
      last = now;
    }
    expect(moved, greaterThan(5000), reason: 'several windows of pages');
    expect(client.stats.queries, lessThanOrEqualTo(5));
  });

  testWidgets('only the row that changed is built again', (tester) async {
    await tester.pumpWidget(app());
    await pump(tester);
    builds.clear();
    records.commit([rows.put((id: 2, price: 5)), rows.put((id: 70, price: 5))]);
    await pump(tester);
    expect(find.text('2: 5'), findsOneWidget);
    expect(builds, [2]);
  });

  testWidgets('one change in 100,000 rows builds one row', (tester) async {
    var lists = 0;
    final all = DataQuery<List<Row>>(
      key: QueryKey(['all']),
      fetcher: (_) => [for (var i = 0; i < 100000; i++) (id: i, price: 1)],
      entities: rows.list,
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: QuerySelector(
          client: client,
          query: all,
          // Only the length matters here, because each row follows its record.
          select: (snapshot) => snapshot.valueOrNull?.length ?? 0,
          builder: (context, length) {
            lists++;
            return ListView.builder(
              itemExtent: 30,
              itemCount: length,
              itemBuilder: (_, index) => StreamBuilder(
                stream: records.watch(rows, index),
                builder: (_, row) {
                  builds.add(index);
                  return Text('$index: ${row.data?.price}');
                },
              ),
            );
          },
        ),
      ),
    );
    await pump(tester);
    expect(find.text('19: 1'), findsOneWidget);
    lists = 0;
    builds.clear();
    for (var price = 2; price < 12; price++) {
      records.commit([
        rows.put((id: 7, price: price)),
        rows.put((id: 50000 + price, price: price)),
      ]);
      await tester.pump();
      await tester.pump();
    }
    expect(find.text('7: 11'), findsOneWidget);
    expect(builds, List.filled(10, 7));
    expect(lists, 0);
  });

  testWidgets('a window that is too small does not load forever', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        itemBuilder: (_, row) => SizedBox(height: 9, child: Text('${row.id}:')),
      ),
    );
    await pump(tester, 60);
    expect(requests, 4);
    for (final by in [-300.0, 300.0]) {
      for (var i = 0; i < 30; i++) {
        await tester.drag(find.byType(CustomScrollView), Offset(0, by));
        await pump(tester);
      }
      final before = requests;
      await pump(tester, 60);
      expect(requests, before);
      expect(before, greaterThan(20), reason: 'it still moves on');
    }
    expect(visible(tester)[0], 0);
  });

  testWidgets('a function made in build builds rows with new state', (
    tester,
  ) async {
    Widget Function(BuildContext, Row) label(String text) =>
        (_, row) => Text('$text${row.id}');
    await tester.pumpWidget(app(itemBuilder: label('a')));
    await pump(tester);
    await tester.pumpWidget(app(itemBuilder: label('b')));
    await pump(tester);
    expect(find.text('b1'), findsOneWidget);
    expect(find.text('a1'), findsNothing);
  });

  testWidgets('a new filter starts at the top', (tester) async {
    await tester.pumpWidget(app());
    await pump(tester);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -2000));
    await pump(tester);
    await tester.pumpWidget(app(filter: 'x'));
    await pump(tester);
    expect(visible(tester)[0], 0);
    expect(client.stats.watchers, lessThanOrEqualTo(4));
  });

  testWidgets('another list with the same rows starts at its top too', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await pump(tester);
    await tester.pumpWidget(app(filter: 'middle', from: 3));
    await pump(tester);
    expect(visible(tester)[3], 0);
    // This one is cached, so there is no loading state in between.
    await tester.pumpWidget(app());
    await pump(tester);
    expect(visible(tester)[0], 0);
  });

  testWidgets('removed rows leave the visible ones in place', (tester) async {
    await tester.pumpWidget(app());
    await pump(tester);
    await tester.drag(
      find.byType(CustomScrollView),
      const Offset(0, -1000),
      touchSlopY: 0,
    );
    await pump(tester);
    final before = visible(tester);
    records.commit([for (var i = 0; i < 5; i++) rows.remove(i)]);
    await pump(tester);
    final after = visible(tester);
    final first = (before.keys.toList()..sort()).firstWhere(
      (id) => before[id]! >= 0,
    );
    expect(after[first], moreOrLessEquals(before[first]!, epsilon: 0.01));
  });

  testWidgets('another user never sees the old rows', (tester) async {
    await tester.pumpWidget(app());
    await pump(tester);
    count = 3;
    await client.changeScope(const DataScope(principal: 'bob'));
    await tester.idle();
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump();
    expect(find.textContaining('5:'), findsNothing);
    await pump(tester);
    expect(visible(tester).keys, [0, 1, 2]);
    expect(find.text('end end'), findsOneWidget);
  });

  testWidgets('off screen it pauses, and shows the new user on return', (
    tester,
  ) async {
    Widget page({required bool onScreen}) =>
        TickerMode(enabled: onScreen, child: app());
    await tester.pumpWidget(page(onScreen: true));
    await pump(tester);
    await tester.pumpWidget(page(onScreen: false));
    builds.clear();
    records.commit([rows.put((id: 1, price: 9))]);
    await pump(tester);
    expect(builds, isEmpty);
    count = 3;
    await client.changeScope(const DataScope(principal: 'bob'));
    await tester.pumpWidget(page(onScreen: true));
    expect(find.textContaining('5:'), findsNothing);
    await pump(tester);
    expect(visible(tester).keys, [0, 1, 2]);
  });

  testWidgets('opening and closing leaves nothing behind', (tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pumpWidget(app(filter: '$i'));
      await pump(tester, 2);
      await tester.pumpWidget(const SizedBox());
      expect(client.stats.watchers, 0);
    }
    clock.advance(const Duration(hours: 1));
    expect(client.stats.queries, 0);
  });
}
