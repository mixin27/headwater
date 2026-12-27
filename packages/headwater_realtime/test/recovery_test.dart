import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late Harness h;
  setUp(() => h = Harness());

  test('events that arrive while data loads are applied once', () async {
    final t = ListTopic(h);
    await t.listen();
    t.source.last.ready();
    await settle();
    t.send([100, 101, 102]);
    expect(t.state.hasValue, isFalse);
    expect(t.state.status, LiveStatus.recovering);
    await t.load(100);
    expect(t.state.valueOrNull, upTo(102));
    expect(t.state.status, LiveStatus.live);
    expect(t.state.position, 102);
    expect(t.stats.duplicates, 1);
  });

  test('a missing event is loaded, and a late one from an old connection '
      'does nothing', () async {
    final t = ListTopic(h);
    await t.start(102);
    t.send([104]);
    await h.advance(tick);
    expect(t.state.status, LiveStatus.recovering);
    expect(t.state.valueOrNull, upTo(102), reason: '104 needs 103');
    t.source.last.drop();
    await h.advance(const Duration(seconds: 1));
    expect(t.source.connections, hasLength(2));
    t.source.last.ready();
    await settle();
    t.send([103], connection: 0);
    await t.load(104);
    t.send([105]);
    t.send([103, 104], connection: 0);
    await h.advance(tick);
    expect(t.state.valueOrNull, upTo(105));
    expect(t.state.status, LiveStatus.live);
    expect(t.stats.gaps, 1);
  });

  test('missed events while disconnected are loaded, and older messages do '
      'nothing afterwards', () async {
    final t = ListTopic(h);
    await t.start(5);
    t.source.last.drop();
    await h.advance(const Duration(seconds: 1));
    expect(t.state.valueOrNull, upTo(5), reason: 'old data stays');
    expect(t.state.isCurrent, isFalse);
    t.source.last.ready();
    await settle();
    expect(t.state.status, LiveStatus.recovering);
    await t.load(9);
    t.send([7, 8, 9, 10]);
    await h.advance(tick);
    expect(t.state.valueOrNull, upTo(10));
  });

  test('an event that is only late needs no load', () async {
    final t = ListTopic(h);
    await t.start(1);
    t.send([3]);
    expect(t.state.status, LiveStatus.recovering);
    await h.advance(tick);
    t.send([2]);
    await h.advance(tick);
    expect(t.state.valueOrNull, [1, 2, 3]);
    expect(t.state.status, LiveStatus.live);
    expect(t.loads.calls, hasLength(1));
    expect(t.stats.lastRecovery, tick);
  });

  test('a source that can repeat events is asked before loading', () async {
    final t = ListTopic(h, canResume: true);
    await t.start(2);
    t.send([4]);
    await h.advance(gapWait);
    expect(t.source.connections, hasLength(2));
    expect(t.source.last.request.after, 2);
    expect(t.source.connections.first.isOpen, isFalse);
    t.source.last.ready(position: 4, resumed: true);
    expect(t.state.status, LiveStatus.recovering, reason: 'not there yet');
    t.send([3]);
    expect(t.state.status, LiveStatus.recovering);
    t.send([4]);
    await h.advance(tick);
    expect(t.state.valueOrNull, [1, 2, 3, 4]);
    expect(t.state.status, LiveStatus.live);
    expect(t.loads.calls, hasLength(1));
  });

  test('a repeat that lacks the event leads to a load', () async {
    final t = ListTopic(h, canResume: true);
    await t.start(2);
    t.send([4]);
    await h.advance(gapWait);
    t.source.last.ready(resumed: true);
    t.send([4]);
    await h.advance(gapWait);
    await h.advance(const Duration(seconds: 1));
    expect(t.source.connections, hasLength(2));
    expect(t.loads.calls, hasLength(2));
    await t.load(4);
    expect(t.state.valueOrNull, upTo(4));
    expect(t.state.status, LiveStatus.live);
  });

  test('a reconnect without news needs no load', () async {
    final t = ListTopic(h);
    await t.start(3);
    t.source.last.drop();
    await h.advance(const Duration(seconds: 1));
    t.source.last.ready(position: 3);
    expect(t.state.status, LiveStatus.live);
    expect(t.loads.calls, hasLength(1));
  });

  test('a heartbeat shows that the last event is missing', () async {
    final t = ListTopic(h);
    await t.start(3);
    t.source.last.send(const LiveHeartbeat(position: 3));
    expect(t.state.status, LiveStatus.live);
    t.source.last.send(const LiveHeartbeat(position: 4));
    expect(t.state.status, LiveStatus.recovering);
    await h.advance(const Duration(milliseconds: 500));
    await t.load(4);
    expect(t.state.valueOrNull, upTo(4));
    expect(t.state.status, LiveStatus.live);
  });

  test('older data than the topic has is not used', () async {
    final t = ListTopic(h);
    await t.start(5);
    t.source.last.drop();
    await h.advance(const Duration(seconds: 1));
    t.source.last.ready();
    await settle();
    await t.load(4);
    expect(t.state.valueOrNull, upTo(5));
    expect(t.state.status, LiveStatus.recovering);
    await h.advance(const Duration(seconds: 1));
    await t.load(5);
    expect(t.state.status, LiveStatus.live);
  });

  test('events that load too late to join lead to another load', () async {
    final t = ListTopic(h);
    await t.listen();
    t.source.last.ready();
    await settle();
    t.send([7]);
    await t.load(5);
    expect(t.state.valueOrNull, upTo(5), reason: 'a real moment, but old');
    expect(t.state.status, LiveStatus.recovering);
    await h.advance(gapWait);
    await h.advance(const Duration(seconds: 1));
    await t.load(6);
    expect(t.state.valueOrNull, upTo(7));
    expect(t.state.status, LiveStatus.live);
  });

  test('a server that counts from the start again is noticed', () async {
    final t = ListTopic(h);
    await t.listen();
    t.source.last.ready(epoch: 'a');
    await settle();
    await t.load(50);
    t.source.last.drop();
    await h.advance(const Duration(seconds: 1));
    t.source.last.ready(epoch: 'b');
    await settle();
    await t.load(2);
    t.send([3]);
    await h.advance(tick);
    expect(t.state.valueOrNull, [1, 2, 3]);
    expect(t.state.status, LiveStatus.live);
  });

  test('gives up after some loads, says so, and tries again later', () async {
    final t = ListTopic(h, policy: const LivePolicy(maxRecoveries: 3));
    await t.start(2);
    t.send([4]);
    await h.advance(const Duration(seconds: 1));
    for (var i = 1; i <= 3; i++) {
      expect(t.loads.calls, hasLength(i + 1));
      await t.loads.fail(i, offline);
      if (i < 3) await h.advance(const Duration(seconds: 2));
    }
    expect(t.state.status, LiveStatus.degraded);
    expect(t.state.failure, offline);
    expect(t.state.valueOrNull, [1, 2]);
    t.send([5, 6, 7]);
    expect(t.stats.waitingEvents, 0, reason: 'they are of no use');
    await h.advance(const Duration(seconds: 59));
    expect(t.loads.calls, hasLength(4));
    await h.advance(const Duration(seconds: 1));
    expect(t.loads.calls, hasLength(5));
    expect(t.state.status, LiveStatus.degraded);
    await t.load(7);
    expect(t.state.status, LiveStatus.live);
    expect(t.state.valueOrNull, upTo(7));
    expect(t.state.failure, isNull);
  });

  test('data that lacks events seen while giving up is not complete', () async {
    final t = ListTopic(h, policy: const LivePolicy(maxRecoveries: 1));
    await t.listen();
    t.source.last.ready();
    await settle();
    await t.loads.fail(0, offline);
    t.send([1, 2, 3]);
    h.client.revalidate(spread: Duration.zero);
    await h.advance(Duration.zero);
    await t.load(2);
    expect(t.state.isCurrent, isFalse, reason: '3 is known to exist');
  });

  test('combined events are applied whole or not at all', () async {
    final t = ListTopic(h);
    await t.start(3);
    t.source.last.send(const LiveEvent(45, position: 5, first: 4));
    await h.advance(tick);
    expect(t.state.valueOrNull, [1, 2, 3, 45]);
    expect(t.state.position, 5);
    t.source.last.send(const LiveEvent(57, position: 7, first: 5));
    await h.advance(tick);
    expect(t.state.position, 5, reason: '5 would count twice');
    expect(t.state.status, LiveStatus.recovering);
    await h.advance(const Duration(seconds: 1));
    await t.load(7);
    expect(t.state.status, LiveStatus.live);
    expect(t.state.position, 7);
  });

  group('without positions', () {
    test('is never called live, and loads after each connection', () async {
      final t = ListTopic(h);
      await t.listen();
      t.source.last.ready();
      await settle();
      await t.loads.succeed(0, const LiveSnapshot([1]));
      expect(t.state.status, LiveStatus.unverified);
      t.source.last.send(const LiveEvent(2));
      await h.advance(tick);
      expect(t.state.valueOrNull, [1, 2]);
      t.source.last.drop();
      await h.advance(const Duration(seconds: 1));
      t.source.last.ready();
      await settle();
      expect(t.loads.calls, hasLength(2));
    });

    test('data that may have an event already is loaded again', () async {
      final t = ListTopic(h);
      await t.listen();
      t.source.last.ready();
      await settle();
      t.source.last.send(const LiveEvent(2));
      await t.loads.succeed(0, const LiveSnapshot([1, 2]));
      expect(t.state.hasValue, isFalse);
      await h.advance(const Duration(seconds: 1));
      await t.loads.succeed(1, const LiveSnapshot([1, 2]));
      expect(t.state.valueOrNull, [1, 2]);
    });

    test('repeated events with the same ID count once', () async {
      final t = ListTopic(h);
      await t.listen();
      t.source.last.ready();
      await settle();
      await t.loads.succeed(0, const LiveSnapshot([]));
      for (final id in ['a', 'b', 'a']) {
        t.source.last.send(LiveEvent(id == 'a' ? 1 : 2, id: id));
      }
      await h.advance(tick);
      expect(t.state.valueOrNull, [1, 2]);
    });
  });

  test('a feed hands on what it kept, even if its data may have it', () async {
    final source = FakeLiveSource<int>();
    final seen = <int>[];
    final feed = LiveFeed<int>(
      key: QueryKey(const ['feed']),
      source: source,
      delivery: LiveDelivery.every,
      onEvents: (_, events) => seen.addAll(events.map((event) => event.data)),
      reload: (_) => null,
    );
    h.hub.watch(feed).listen((_) {});
    await settle();
    source.last.ready();
    await settle();
    for (final position in [1, 3, 4]) {
      source.last.send(LiveEvent(position, position: position));
    }
    await h.advance(const Duration(seconds: 1));
    await h.advance(tick);
    expect(seen, [1, 3, 4]);
    expect(h.hub.peek(feed).status, LiveStatus.live);
    expect(h.hub.peek(feed).position, 4);
  });

  group('newest values', () {
    LiveEvent<int> value(String id, int position, int data) =>
        LiveEvent(data, id: id, position: position);

    late FakeLiveSource<int> source;
    late FakeSource<LiveSnapshot<Map<String, int>>> loads;
    late LiveView<Map<String, int>, int> view;
    LiveState<Map<String, int>> state() => h.hub.peek(view);

    setUp(() async {
      source = FakeLiveSource();
      loads = FakeSource();
      view = LiveView(
        key: QueryKey(const ['prices']),
        source: source,
        delivery: LiveDelivery.latest,
        load: loads.fetch,
        apply: (value, events) => {
          ...value,
          for (final event in events) event.id! as String: event.data,
        },
      );
      h.hub.watch(view).listen((_) {});
      await settle();
      source.last.ready();
      await settle();
      await loads.succeed(0, const LiveSnapshot({'a': 1, 'b': 1}, through: 2));
      await h.advance(Duration.zero);
    });

    test('replace each other before they are applied', () async {
      for (var i = 3; i <= 102; i++) {
        source.last.send(value('a', i, i));
      }
      expect(h.hub.stats[view.key]!.waitingEvents, 1);
      await h.advance(tick);
      expect(state().valueOrNull, {'a': 102, 'b': 1});
      expect(h.hub.stats[view.key]!.replaced, 99);
      expect(state().position, 102);
    });

    test('show at once although others are missing', () async {
      source.last.send(value('a', 4, 4));
      await h.advance(tick);
      expect(state().valueOrNull, {'a': 4, 'b': 1});
      expect(state().status, LiveStatus.recovering);
      // Older than the event that is shown already.
      await h.advance(const Duration(seconds: 1));
      await loads.succeed(1, const LiveSnapshot({'a': 1, 'b': 3}, through: 3));
      expect(state().valueOrNull, {'a': 4, 'b': 3});
      expect(state().status, LiveStatus.live);
    });

    test('never go back when an earlier event is late', () async {
      source.last.send(value('a', 5, 5));
      await h.advance(tick);
      source.last.send(value('a', 4, 4));
      await h.advance(tick);
      expect(state().valueOrNull!['a'], 5);
      source.last.send(value('b', 3, 3));
      await h.advance(tick);
      expect(state().valueOrNull, {'a': 5, 'b': 3});
      expect(state().status, LiveStatus.live);
      expect(loads.calls, hasLength(1));
    });

    test('stay when loaded data is older and still not complete', () async {
      source.last.send(value('a', 5, 5));
      await h.advance(const Duration(seconds: 1));
      await loads.succeed(1, const LiveSnapshot({'a': 1, 'b': 3}, through: 3));
      expect(state().status, LiveStatus.recovering, reason: '4 is missing');
      expect(state().valueOrNull, {'a': 5, 'b': 3});
    });

    test('need an ID', () async {
      source.last.send(const LiveEvent(9, position: 3));
      await h.advance(tick);
      expect(state().status, LiveStatus.degraded);
      expect(state().failure, isA<ConfigurationFailure>());
      expect(source.openConnections, 0);
    });
  });
}
