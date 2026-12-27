import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:headwater_testing/headwater_testing.dart';

const _alice = DataScope(principal: 'alice');
const _bob = DataScope(principal: 'bob');
const _tick = Duration(milliseconds: 100);

void main() {
  late FakeClock clock;
  late DataClient client;
  late FakeLiveSource<int> source;
  late LiveView<Map<String, int>, int> prices;
  late List<String> frames;

  setUp(() {
    clock = FakeClock();
    source = FakeLiveSource();
    frames = [];
    client = DataClient(
      scope: _alice,
      config: ClientConfig(clock: clock),
    );
    prices = LiveView(
      key: QueryKey(const ['prices']),
      source: source,
      delivery: LiveDelivery.latest,
      load: (_) => const LiveSnapshot({'a': 1, 'b': 1}, through: 0),
      apply: (value, events) => {
        ...value,
        for (final event in events) event.id! as String: event.data,
      },
    );
  });
  tearDown(() async {
    await client.close();
    await settle();
    expect(clock.activeTimers, 0);
    expect(source.openConnections, 0);
  });

  Widget price(String id, {Key? key}) => LiveSelector(
    key: key,
    topic: prices,
    select: (state) => state.valueOrNull?[id],
    builder: (_, price) {
      frames.add('$id $price');
      return Text('$price', textDirection: TextDirection.ltr);
    },
  );

  Widget app(Widget child) =>
      DataClientScope.value(client: client, child: child);

  Future<void> advance(WidgetTester tester, [Duration time = _tick]) async {
    await settle();
    clock.advance(time);
    await settle();
    await tester.pump();
  }

  /// Shows [child] and connects.
  Future<void> show(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(app(child));
    await settle();
    source.last.ready();
    await advance(tester);
  }

  void send(String id, int position, int data) =>
      source.last.send(LiveEvent(data, id: id, position: position));

  testWidgets('builds from each state', (tester) async {
    await show(
      tester,
      LiveBuilder(
        topic: prices,
        builder: (_, state) {
          frames.add('${state.valueOrNull?['a']} ${state.status.name}');
          return const SizedBox();
        },
      ),
    );
    send('a', 1, 5);
    await advance(tester);
    send('a', 3, 7);
    await advance(tester);
    expect(frames, ['null connecting', '1 live', '5 live', '7 recovering']);
  });

  testWidgets('a row rebuilds only for its own value', (tester) async {
    await show(tester, Column(children: [price('a'), price('b')]));
    frames.clear();
    for (var i = 1; i <= 20; i++) {
      send('a', i, 100 + i);
      await advance(tester);
    }
    expect(frames, [for (var i = 1; i <= 20; i++) 'a ${100 + i}']);
    expect(source.connections, hasLength(1));
  });

  testWidgets('many events lead to one frame', (tester) async {
    await show(tester, price('a'));
    frames.clear();
    for (var i = 1; i <= 1000; i++) {
      send('a', i, i);
    }
    await advance(tester);
    expect(frames, ['a 1000']);
  });

  testWidgets('off screen it rests, and returns with the newest value', (
    tester,
  ) async {
    final row = price('a');
    await show(tester, TickerMode(enabled: true, child: row));
    await tester.pumpWidget(app(TickerMode(enabled: false, child: row)));
    frames.clear();
    for (var i = 1; i <= 5; i++) {
      send('a', i, i * 10);
      await advance(tester);
    }
    expect(frames, isEmpty);
    await tester.pumpWidget(app(TickerMode(enabled: true, child: row)));
    expect(frames, ['a 50']);
  });

  testWidgets('a hidden app does not rebuild', (tester) async {
    await show(tester, price('a'));
    final binding = tester.binding;
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
    ]) {
      binding.handleAppLifecycleStateChanged(state);
    }
    frames.clear();
    send('a', 1, 9);
    await advance(tester);
    expect(frames, isEmpty);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    expect(frames, ['a 9']);
  });

  testWidgets('no frame shows data of the old user', (tester) async {
    await show(tester, price('a'));
    send('a', 1, 666);
    await advance(tester);
    frames.clear();
    unawaited(client.changeScope(_bob));
    await settle();
    await tester.pump();
    expect(source.last.request.scope, _bob);
    source.last.ready();
    await advance(tester);
    expect(frames, isNot(contains('a 666')));
    expect(frames.last, 'a 1');
  });

  testWidgets('returns with the new user after a change off screen', (
    tester,
  ) async {
    final row = price('a');
    await show(tester, TickerMode(enabled: true, child: row));
    send('a', 1, 666);
    await advance(tester);
    await tester.pumpWidget(app(TickerMode(enabled: false, child: row)));
    unawaited(client.changeScope(_bob));
    await settle();
    await tester.pump();
    frames.clear();
    await tester.pumpWidget(app(TickerMode(enabled: true, child: row)));
    expect(frames, ['a null'], reason: 'the first frame is clean already');
    await settle();
    source.last.ready();
    await advance(tester);
    expect(frames, ['a null', 'a 1']);
  });

  testWidgets('leaving the screen closes the connection after a while', (
    tester,
  ) async {
    await show(tester, price('a'));
    await tester.pumpWidget(app(const SizedBox()));
    await advance(tester, const Duration(seconds: 9));
    expect(source.openConnections, 1);
    await tester.pumpWidget(app(price('a')));
    expect(frames.last, 'a 1', reason: 'the value is still there');
    await tester.pumpWidget(app(const SizedBox()));
    await advance(tester, const Duration(seconds: 10));
    expect(source.openConnections, 0);
  });

  testWidgets('uses a hub that the app created', (tester) async {
    final hub = LiveHub(client);
    late LiveHub found;
    await tester.pumpWidget(
      DataClientScope.value(
        client: client,
        live: hub,
        child: Builder(
          builder: (context) {
            found = DataClientScope.liveOf(context);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(found, same(hub));
    await tester.pumpWidget(const SizedBox());
    expect(hub.peek(prices).hasValue, isFalse);
    hub.watch(prices).listen((_) {});
    await settle();
    expect(source.connections, hasLength(1), reason: 'it is still open');
  });

  testWidgets('another topic replaces the first one', (tester) async {
    await show(tester, price('a'));
    final other = LiveView<Map<String, int>, int>(
      key: QueryKey(const ['other']),
      source: source,
      delivery: LiveDelivery.latest,
      load: (_) => const LiveSnapshot({'a': 77}, through: 0),
      apply: (value, _) => value,
    );
    prices = other;
    await tester.pumpWidget(app(price('a')));
    expect(frames.last, 'a null');
    await settle();
    source.last.ready();
    await advance(tester);
    expect(frames.last, 'a 77');
  });
}
