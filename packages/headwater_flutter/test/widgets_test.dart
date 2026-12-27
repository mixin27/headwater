import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:headwater_testing/headwater_testing.dart';

const _alice = DataScope(principal: 'alice');
const _bob = DataScope(principal: 'bob');

void main() {
  late FakeClock clock;
  late DataClient client;
  late FakeSource<String> source;
  late List<String> frames;

  setUp(() {
    clock = FakeClock();
    source = FakeSource();
    frames = [];
    client = DataClient(
      scope: _alice,
      config: ClientConfig(
        clock: clock,
        defaultPolicy: const QueryPolicy(retry: RetryPolicy.none()),
      ),
    );
  });
  tearDown(() async {
    await client.close();
    expect(clock.activeTimers, 0);
  });

  DataQuery<String> item([String key = 'a']) =>
      DataQuery(key: QueryKey([key]), fetcher: source.fetch);

  Widget view({
    String key = 'a',
    ReadMode? mode,
    Duration? pollInterval,
    Key? widgetKey,
  }) => QueryBuilder(
    key: widgetKey,
    query: item(key),
    mode: mode,
    pollInterval: pollInterval,
    builder: (_, snapshot) {
      final text =
          '${snapshot.valueOrNull}'
          '${snapshot.activity == FetchActivity.fetching ? ' loading' : ''}'
          '${snapshot.failure == null ? '' : ' failed'}';
      frames.add(text);
      return Text(text, textDirection: TextDirection.ltr);
    },
  );

  Widget app(Widget child) =>
      DataClientScope.value(client: client, child: child);

  Future<void> show(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(app(child));
    await tester.pump();
  }

  Future<void> load(WidgetTester tester, int call, String value) async {
    await source.succeed(call, value);
    await tester.pump();
  }

  testWidgets('low memory removes what no widget shows', (tester) async {
    final other = client.fetch(item('b'));
    await settle();
    await source.succeed(0, 'unused');
    await other;
    await show(tester, view());
    await source.succeed(1, 'shown');
    tester.binding.handleMemoryPressure();
    expect(client.peek(item('b')).hasValue, isFalse);
    expect(client.peek(item()).valueOrNull, 'shown');
    await tester.pumpWidget(const SizedBox());
    tester.binding.handleMemoryPressure();
    expect(client.peek(item()).hasValue, isTrue, reason: 'the scope is gone');
  });

  testWidgets('shows loading in the first frame, then each state', (
    tester,
  ) async {
    await tester.pumpWidget(app(view()));
    expect(frames, ['null loading']);
    await tester.pump();
    await load(tester, 0, 'one');
    expect(find.text('one'), findsOneWidget);
    client.refresh(item()).ignore();
    await settle();
    await tester.pump();
    await source.fail(1);
    await tester.pump();
    expect(frames, ['null loading', 'one', 'one loading', 'one failed']);
  });

  testWidgets('a cached value is there in the first frame', (tester) async {
    await show(tester, view());
    await load(tester, 0, 'one');
    await show(tester, const SizedBox());
    frames.clear();
    await tester.pumpWidget(app(view()));
    expect(frames, ['one']);
    expect(source.calls, hasLength(1));
  });

  testWidgets('rebuilding does not load or subscribe again', (tester) async {
    for (var i = 0; i < 5; i++) {
      await show(tester, view());
    }
    expect(source.calls, hasLength(1));
    expect(client.stats.watchers, 1);
    await load(tester, 0, 'one');
    for (var i = 0; i < 5; i++) {
      await show(tester, view(mode: ReadMode.cacheAndNetwork));
      if (i == 0) await load(tester, 1, 'two');
    }
    expect(source.calls, hasLength(2), reason: 'only for the new mode');
  });

  testWidgets('a new key shows the new data, never the old', (tester) async {
    await show(tester, view());
    await load(tester, 0, 'one');
    frames.clear();
    await show(tester, view(key: 'b'));
    expect(frames, ['null loading']);
    expect(client.stats.watchers, 1);
    await load(tester, 1, 'two');
    expect(frames.last, 'two');
  });

  testWidgets('networkFirst does not flash the old value', (tester) async {
    await show(tester, view());
    await load(tester, 0, 'one');
    frames.clear();
    await show(
      tester,
      view(mode: ReadMode.networkFirst, widgetKey: UniqueKey()),
    );
    expect(frames, ['null loading']);
    await load(tester, 1, 'two');
    expect(frames.last, 'two');
  });

  testWidgets('another user never sees the old data', (tester) async {
    await show(tester, view());
    await load(tester, 0, 'secret');
    frames.clear();
    await client.changeScope(_bob);
    await tester.pump();
    await tester.pump();
    expect(frames.join(), isNot(contains('secret')));
    expect(source.calls.last.context.scope, _bob);
    await load(tester, 1, 'bob');
    expect(find.text('bob'), findsOneWidget);
    expect(client.stats.watchers, 1);
  });

  testWidgets('off screen it pauses, and returns without old data', (
    tester,
  ) async {
    Widget page({required bool onScreen}) => TickerMode(
      enabled: onScreen,
      child: view(pollInterval: const Duration(seconds: 5)),
    );
    await show(tester, page(onScreen: true));
    await load(tester, 0, 'secret');
    await show(tester, page(onScreen: false));
    clock.advance(const Duration(minutes: 1));
    await tester.pump();
    expect(source.calls, hasLength(1), reason: 'no polling');
    await client.changeScope(_bob);
    frames.clear();
    await show(tester, page(onScreen: true));
    expect(frames, isNotEmpty);
    expect(frames.join(), isNot(contains('secret')));
    await load(tester, 1, 'bob');
    expect(frames.last, 'bob');
  });

  testWidgets('a networkFirst widget returns without old data too', (
    tester,
  ) async {
    Widget page({required bool onScreen}) => TickerMode(
      enabled: onScreen,
      child: view(mode: ReadMode.networkFirst),
    );
    await show(tester, page(onScreen: true));
    await load(tester, 0, 'secret');
    await show(tester, page(onScreen: false));
    await client.changeScope(_bob);
    frames.clear();
    await show(tester, page(onScreen: true));
    expect(frames, isNotEmpty);
    expect(frames.join(), isNot(contains('secret')));
    await load(tester, 1, 'bob');
    expect(frames.last, 'bob');
  });

  testWidgets('hiding the app stops polling, returning reloads once', (
    tester,
  ) async {
    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    await show(tester, view(pollInterval: const Duration(seconds: 5)));
    await load(tester, 0, 'one');
    go([AppLifecycleState.inactive, AppLifecycleState.hidden]);
    go([AppLifecycleState.paused]);
    clock.advance(const Duration(minutes: 1));
    await settle();
    expect(source.calls, hasLength(1));
    client.invalidate(QueryKey(['other']));
    go([
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    clock.advance(const Duration(seconds: 1));
    await tester.pump();
    expect(source.calls, hasLength(2));
    await load(tester, 1, 'two');
    expect(frames.last, 'two');
  });

  testWidgets('a selector rebuilds only when its part changes', (tester) async {
    final lengths = <int>[];
    await show(
      tester,
      QuerySelector(
        query: item(),
        select: (snapshot) => snapshot.valueOrNull?.length ?? 0,
        builder: (_, length) {
          lengths.add(length);
          return const SizedBox();
        },
      ),
    );
    await load(tester, 0, 'one');
    for (final (i, value) in ['two', 'six', 'four'].indexed) {
      client.refresh(item()).ignore();
      await tester.pump();
      await load(tester, i + 1, value);
    }
    expect(lengths, [0, 3, 4]);
  });

  testWidgets('opening and closing screens leaves nothing behind', (
    tester,
  ) async {
    for (var i = 0; i < 50; i++) {
      await show(
        tester,
        view(key: '$i', pollInterval: const Duration(seconds: 5)),
      );
      expect(client.stats.watchers, 1);
      await load(tester, i, '$i');
    }
    await show(tester, const SizedBox());
    expect(client.stats.watchers, 0);
    clock.advance(const Duration(hours: 1));
    expect(client.stats.queries, 0);
    expect(clock.activeTimers, 0);
  });

  testWidgets('a mistake is shown as a failure, without a loop', (
    tester,
  ) async {
    await show(tester, view());
    await load(tester, 0, 'one');
    DataFailure? failure;
    await show(
      tester,
      QueryBuilder<int>(
        query: DataQuery(key: QueryKey(['a']), fetcher: (_) => 1),
        builder: (_, snapshot) {
          failure = snapshot.failure;
          return const SizedBox();
        },
      ),
    );
    await tester.pump();
    expect(failure, isA<ConfigurationFailure>());
  });

  testWidgets('a scope closes only a client it created', (tester) async {
    await show(tester, const SizedBox());
    await tester.pumpWidget(const SizedBox());
    expect(client.isClosed, isFalse);

    final owned = DataClient();
    var created = 0;
    Widget owner() => DataClientScope(
      create: () {
        created++;
        return owned;
      },
      child: Builder(
        builder: (context) {
          expect(DataClientScope.of(context), same(owned));
          return const SizedBox();
        },
      ),
    );
    await tester.pumpWidget(owner());
    await tester.pumpWidget(owner());
    expect(created, 1);
    await tester.pumpWidget(const SizedBox());
    expect(owned.isClosed, isTrue);
  });

  testWidgets('a missing scope is explained', (tester) async {
    await tester.pumpWidget(view());
    expect('${tester.takeException()}', contains('DataClientScope'));
  });
}
