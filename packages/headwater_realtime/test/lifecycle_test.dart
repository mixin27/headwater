import 'dart:async';

import 'package:test/test.dart';

import 'support/harness.dart';

const _access = AccessFailure(AccessProblem.unauthenticated);

void main() {
  late Harness h;
  setUp(() => h = Harness());

  test('listeners share one connection, and it stays for a while', () async {
    final t = ListTopic(h);
    final first = h.hub.watch(t.view).listen(t.states.add);
    final second = h.hub.watch(t.view).listen(t.states.add);
    await settle();
    expect(t.source.connections, hasLength(1));
    t.source.last.ready();
    await settle();
    await t.load(1);
    await first.cancel();
    await second.cancel();
    await h.advance(const Duration(seconds: 9));
    t.send([2]);
    final values = <List<int>?>[];
    h.hub.watch(t.view).listen((s) => values.add(s.valueOrNull));
    await h.advance(tick);
    expect(values.last, [1, 2]);
    expect(t.source.connections, hasLength(1));
  });

  test('the connection closes after the last listener', () async {
    final t = ListTopic(h);
    final subscription = h.hub.watch(t.view).listen((_) {});
    await settle();
    t.source.last.ready();
    await settle();
    await subscription.cancel();
    await h.advance(const Duration(seconds: 10));
    expect(t.source.openConnections, 0);
    expect(h.hub.stats, isEmpty);
    // The client keeps a place for the load for a moment after cancelling it.
    await h.advance(h.client.config.cancelGrace);
    expect(h.clock.activeTimers, 0);
    expect(t.loads.calls.single.isCancelled, isTrue);
  });

  test('updates come at most once per interval, and at once after a quiet '
      'time', () async {
    final t = ListTopic(h);
    await t.start(0);
    await h.advance(const Duration(seconds: 1));
    t.states.clear();
    for (var i = 1; i <= 100; i++) {
      t.send([i]);
      await h.advance(const Duration(milliseconds: 10));
    }
    expect(t.states.length, inInclusiveRange(10, 11));
    expect(t.states.first.valueOrNull, [1]);
    await h.advance(tick);
    expect(t.states.last.valueOrNull, upTo(100));
  });

  test('a paused listener gets only the newest state', () async {
    final t = ListTopic(h);
    final states = <LiveState<List<int>>>[];
    // ignore: cancel_subscriptions
    final subscription = h.hub.watch(t.view).listen(states.add);
    await settle();
    t.source.last.ready();
    await settle();
    await t.load(0);
    await h.advance(tick);
    states.clear();
    subscription.pause();
    for (var i = 1; i <= 5; i++) {
      t.send([i]);
      await h.advance(tick);
    }
    expect(states, isEmpty);
    expect(t.state.valueOrNull, upTo(5), reason: 'the topic goes on');
    subscription.resume();
    await settle();
    expect(states.single.valueOrNull, upTo(5));
  });

  test('another user gets nothing of the old one', () async {
    final t = ListTopic(h);
    var isDone = false;
    h.hub.watch(t.view).listen(t.states.add, onDone: () => isDone = true);
    await settle();
    t.source.last.ready();
    await settle();
    await t.load(3);
    t.send([4]);
    unawaited(h.client.changeScope(bob));
    expect(t.source.last.isOpen, isFalse);
    t.send([5]);
    await settle();
    expect(isDone, isTrue);
    expect(t.states.last.hasValue, isFalse);
    expect(t.states.last.failure, isA<ScopeChangedFailure>());
    await t.listen();
    expect(t.state.hasValue, isFalse);
    expect(t.source.last.request.scope, bob);
    expect(t.source.last.request.after, isNull);
  });

  test('a load for the old user has no effect', () async {
    final t = ListTopic(h);
    await t.listen();
    t.source.last.ready();
    await settle();
    unawaited(h.client.changeScope(bob));
    await t.listen();
    await t.loads.succeed(0, const LiveSnapshot([1], through: 1));
    expect(t.state.hasValue, isFalse);
  });

  test('a feed gets nothing after the scope changed, even in the middle of '
      'its own work', () async {
    final source = FakeLiveSource<int>();
    final seen = <int>[];
    LiveContext? context;
    final feed = LiveFeed<int>(
      key: QueryKey(const ['feed']),
      source: source,
      delivery: LiveDelivery.every,
      onEvents: (c, events) {
        context = c;
        seen.addAll(events.map((event) => event.data));
        unawaited(h.client.changeScope(bob));
      },
      reload: (_) => 0,
    );
    h.hub.watch(feed).listen((_) {});
    await settle();
    source.last.ready();
    await settle();
    source.last.send(const LiveEvent(1, position: 1));
    await h.advance(tick);
    source.last.send(const LiveEvent(2, position: 2));
    await h.advance(tick);
    expect(seen, [1]);
    expect(context!.scope, alice);
    expect(context!.cancelSignal.isCancelled, isTrue);
    expect(h.hub.stats, isEmpty);
  });

  test('waits longer after each lost connection, but not when asked', () async {
    final t = ListTopic(h);
    await t.listen();
    final waits = <Duration>[];
    for (var i = 1; i <= 9; i++) {
      final from = h.clock.elapsed();
      t.source.last.drop();
      await settle();
      while (t.source.connections.length == i) {
        await h.advance(const Duration(milliseconds: 50));
      }
      waits.add(h.clock.elapsed() - from);
    }
    expect(waits.first, lessThanOrEqualTo(const Duration(milliseconds: 550)));
    expect(waits.last, greaterThanOrEqualTo(const Duration(seconds: 15)));
    expect(waits.last, lessThanOrEqualTo(const Duration(milliseconds: 30050)));
    t.source.last.drop();
    await settle();
    h.client.revalidate(spread: Duration.zero);
    await h.advance(Duration.zero);
    expect(t.source.connections, hasLength(11));
  });

  test('a connection that never becomes ready is given up', () async {
    final t = ListTopic(h);
    await t.listen();
    await h.advance(const Duration(seconds: 30));
    expect(t.state.failure, isA<TransportFailure>());
    expect(t.source.connections.first.isOpen, isFalse);
    await h.advance(const Duration(seconds: 1));
    expect(t.source.connections, hasLength(2));
  });

  test(
    'a silent connection is given up if the source has a heartbeat',
    () async {
      final t = ListTopic(
        h,
        policy: const LivePolicy(idleTimeout: Duration(seconds: 10)),
      );
      await t.start(0);
      for (var i = 0; i < 5; i++) {
        await h.advance(const Duration(seconds: 8));
        t.source.last.send(const LiveHeartbeat());
      }
      expect(t.source.connections, hasLength(1));
      await h.advance(const Duration(seconds: 12));
      expect(t.source.connections, hasLength(2));
    },
  );

  test('credentials get a second chance, then the data goes', () async {
    final t = ListTopic(h);
    await t.start(2);
    t.source.last.drop(_access);
    await h.advance(const Duration(seconds: 1));
    expect(t.source.connections, hasLength(2));
    expect(t.state.hasValue, isTrue);
    t.source.last.drop(_access);
    await h.advance(const Duration(minutes: 5));
    expect(t.source.connections, hasLength(2));
    expect(t.state.hasValue, isFalse);
    expect(t.state.status, LiveStatus.degraded);
    expect(t.state.failure, _access);
    // The user signed in again.
    h.client.revalidate(spread: Duration.zero);
    await h.advance(Duration.zero);
    t.source.last.ready();
    await settle();
    await t.load(2);
    expect(t.state.status, LiveStatus.live);
  });

  test('an error in apply counts as missing data', () async {
    final source = FakeLiveSource<int>();
    var loads = 0;
    final view = LiveView<int, int>(
      key: QueryKey(const ['sum']),
      source: source,
      delivery: LiveDelivery.every,
      load: (_) => LiveSnapshot(100, through: loads++ == 0 ? 0 : 1),
      apply: (value, events) => throw StateError('cannot'),
    );
    h.hub.watch(view).listen((_) {});
    await settle();
    source.last.ready();
    await settle();
    source.last.send(const LiveEvent(1, position: 1));
    await h.advance(tick);
    expect(h.hub.peek(view).failure, isA<DataFormatFailure>());
    expect(h.hub.peek(view).isCurrent, isFalse);
    await h.advance(const Duration(seconds: 1));
    expect(h.hub.peek(view).status, LiveStatus.live);
    expect(loads, 2);
  });

  test('a handler that always fails is not tried in a tight loop', () async {
    final source = FakeLiveSource<int>();
    var loads = 0;
    final feed = LiveFeed<int>(
      key: QueryKey(const ['feed']),
      source: source,
      delivery: LiveDelivery.every,
      onEvents: (_, _) => throw StateError('always'),
      reload: (_) {
        loads++;
        return null;
      },
    );
    h.hub.watch(feed).listen((_) {});
    await settle();
    source.last.ready();
    await settle();
    for (var i = 1; i <= 600; i++) {
      source.last.send(LiveEvent(i, position: i));
      await h.advance(tick);
    }
    expect(loads, lessThan(10));
    expect(h.hub.peek(feed).status, LiveStatus.degraded);
  });

  test('two topics with one key must agree', () async {
    final t = ListTopic(h);
    await t.listen();
    final other = LiveView<String, int>(
      key: t.view.key,
      source: t.source,
      delivery: LiveDelivery.every,
      load: (_) => const LiveSnapshot(''),
      apply: (value, _) => value,
    );
    await expectLater(
      h.hub.watch(other),
      emitsError(isA<ConfigurationFailure>()),
    );
  });

  test('a topic can be followed by wider types', () async {
    final t = ListTopic(h);
    final LiveTopic<Object?, Object?> wide = t.view;
    final values = <Object?>[];
    h.hub.watch(wide).listen((state) => values.add(state.valueOrNull));
    await t.start(2);
    expect(values.last, [1, 2]);
    expect(h.hub.peek(wide).valueOrNull, [1, 2]);
    expect(t.source.connections, hasLength(1));
  });

  test('reports what happened without data', () async {
    final t = ListTopic(h);
    await t.start(1);
    t.send([3]);
    await h.advance(const Duration(seconds: 1));
    await t.load(3);
    await settle();
    final kinds = [
      for (final event in h.observer.events)
        if (event.kind.name.startsWith('live')) event.kind,
    ];
    expect(kinds, [
      DataEventKind.liveConnected,
      DataEventKind.liveRecovered,
      DataEventKind.liveGap,
      DataEventKind.liveRecovered,
    ]);
    expect(h.observer.events.last.label, 'list');
  });

  test('opening and closing again and again leaves nothing behind', () async {
    final t = ListTopic(h);
    for (var round = 0; round < 200; round++) {
      final subscriptions = [
        for (var i = 0; i < 3; i++) h.hub.watch(t.view).listen((_) {}),
      ];
      await settle();
      subscriptions[1].pause();
      if (round.isEven) t.source.last.ready();
      await settle();
      if (round % 4 == 0) {
        await t.load(round);
        t.send([round + 2]);
      }
      if (round % 5 == 0) t.source.last.drop();
      await h.advance(tick);
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      await h.advance(const Duration(seconds: 10));
      await h.advance(h.client.config.cancelGrace);
      expect(h.hub.stats, isEmpty);
      expect(t.source.openConnections, 0);
      expect(h.clock.activeTimers, 0);
      expect(h.client.stats.requests, 0);
    }
  });

  test('closing the hub leaves the client open', () async {
    final t = ListTopic(h);
    await t.start(1);
    h.hub.close();
    expect(t.source.openConnections, 0);
    expect(h.client.isClosed, isFalse);
    await expectLater(h.hub.watch(t.view), emitsError(isA<ClosedFailure>()));
  });
}
