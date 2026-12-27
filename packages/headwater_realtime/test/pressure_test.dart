import 'dart:async';

import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  const small = LivePolicy(maxEvents: 10);

  test('applies early instead of letting events pile up', () async {
    final t = ListTopic(Harness(), policy: small);
    await t.start(0);
    t.send([for (var i = 1; i <= 1000; i++) i]);
    await t.h.advance(tick);
    expect(t.stats.maxWaitingEvents, lessThanOrEqualTo(11));
    expect(t.state.valueOrNull, upTo(1000));
    expect(t.stats.overflows, 0);
  });

  test('ordered events that do not fit while data loads are loaded again, '
      'never skipped', () async {
    final t = ListTopic(Harness(), policy: small);
    await t.listen();
    t.source.last.ready();
    await settle();
    t.send([for (var i = 1; i <= 25; i++) i]);
    expect(t.stats.overflows, 2);
    expect(t.stats.maxWaitingEvents, lessThanOrEqualTo(11));
    await t.load(5);
    expect(t.state.status, LiveStatus.recovering);
    await t.h.advance(const Duration(seconds: 1));
    await t.h.advance(const Duration(seconds: 1));
    await t.load(25);
    expect(t.state.status, LiveStatus.live);
    expect(t.state.valueOrNull, upTo(25));
  });

  test('events that did not fit are missed even if no other follows', () async {
    final t = ListTopic(Harness(), policy: small);
    await t.listen();
    t.source.last.ready();
    await settle();
    t.send([for (var i = 1; i <= 11; i++) i]);
    expect(t.stats.waitingEvents, 0);
    await t.load(5);
    expect(t.state.isCurrent, isFalse);
  });

  test(
    'events without a position that did not fit lead to another load',
    () async {
      final h = Harness();
      final source = FakeLiveSource<int>();
      final loads = <Completer<int?>>[];
      final feed = LiveFeed<int>(
        key: QueryKey(const ['feed']),
        source: source,
        delivery: LiveDelivery.every,
        policy: small,
        onEvents: (_, _) {},
        reload: (_) => (loads..add(Completer())).last.future,
      );
      h.hub.watch(feed).listen((_) {});
      await settle();
      source.last.ready();
      await settle();
      for (var i = 0; i < 11; i++) {
        source.last.send(LiveEvent(i));
      }
      loads[0].complete(null);
      await settle();
      expect(h.hub.peek(feed).isCurrent, isFalse);
      await h.advance(const Duration(seconds: 1));
      expect(loads, hasLength(2));
      loads[1].complete(null);
      await settle();
      expect(h.hub.peek(feed).status, LiveStatus.unverified);
    },
  );

  test('a source that can wait is asked to', () async {
    final t = ListTopic(Harness(), policy: small, canPause: true);
    await t.listen();
    t.source.last.ready();
    await settle();
    t.send([for (var i = 1; i <= 11; i++) i]);
    expect(t.source.last.isPaused, isTrue);
    expect(t.stats.overflows, 0);
    await t.load(0);
    await t.h.advance(tick);
    expect(t.source.last.isPaused, isFalse);
    expect(t.state.valueOrNull, upTo(11));
    expect(t.state.status, LiveStatus.live);
  });

  test('a source is not asked to wait for the event it must send', () async {
    final t = ListTopic(Harness(), policy: small, canPause: true);
    await t.start(1);
    t.send([for (var i = 3; i <= 14; i++) i]);
    expect(t.source.last.isPaused, isFalse);
    expect(t.state.status, LiveStatus.recovering);
    await t.h.advance(const Duration(seconds: 1));
    await t.load(14);
    expect(t.state.valueOrNull, upTo(14));
  });

  test('newest values take one place for each ID', () async {
    final t = ListTopic(
      Harness(),
      delivery: LiveDelivery.latest,
      policy: small,
    );
    await t.listen();
    t.source.last.ready();
    await settle();
    for (var i = 1; i <= 1000; i++) {
      t.source.last.send(LiveEvent(i, id: i % 5, position: i));
    }
    expect(t.stats.waitingEvents, 5);
    expect(t.stats.overflows, 0);
    await t.load(0);
    expect(t.state.valueOrNull, [996, 997, 998, 999, 1000]);
    expect(t.state.status, LiveStatus.live);
  });

  test('bytes are limited too', () async {
    final t = ListTopic(Harness(), policy: const LivePolicy(maxBytes: 1000));
    await t.listen();
    t.source.last.ready();
    await settle();
    for (var i = 1; i <= 11; i++) {
      t.source.last.send(LiveEvent(i, position: i, size: 100));
    }
    expect(t.stats.overflows, 1);
    expect(t.stats.waitingEvents, 0);
  });

  test('all topics share a limit, and the largest one makes room', () async {
    final h = Harness(maxEvents: 100);
    final sources = [for (var i = 0; i < 3; i++) FakeLiveSource<int>()];
    final views = [
      for (final (i, source) in sources.indexed)
        LiveView<int, int>(
          key: QueryKey(['topic', i]),
          source: source,
          delivery: LiveDelivery.every,
          load: (_) => Completer<LiveSnapshot<int>>().future,
          apply: (value, _) => value,
        ),
    ];
    for (final view in views) {
      h.hub.watch(view).listen((_) {});
    }
    await settle();
    void send(int topic, int count) {
      for (var i = 1; i <= count; i++) {
        sources[topic].last.send(LiveEvent(i, position: i));
      }
    }

    for (final source in sources) {
      source.last.ready();
    }
    send(0, 20);
    send(1, 60);
    send(2, 21);
    expect(h.hub.waitingEvents, 41);
    expect([for (final s in h.hub.stats.values) s.overflows], [0, 1, 0]);
  });

  group('a feed that saves events', () {
    late Harness h;
    late FakeLiveSource<int> source;
    final batches = <List<int>>[];
    var saves = <Completer<void>>[];
    var reloads = 0;

    LiveFeed<int> feed({bool canPause = false, bool canResume = false}) {
      source = FakeLiveSource(canPause: canPause, canResume: canResume);
      batches.clear();
      saves = [];
      reloads = 0;
      return LiveFeed(
        key: QueryKey(const ['feed']),
        source: source,
        delivery: LiveDelivery.every,
        policy: small,
        onEvents: (context, events) {
          batches.add([for (final event in events) event.data]);
          saves.add(Completer());
          return saves.last.future;
        },
        reload: (_) {
          reloads++;
          return 0;
        },
      );
    }

    Future<void> begin(LiveFeed<int> feed) async {
      h.hub.watch(feed).listen((_) {});
      await settle();
      source.last.ready();
      await settle();
    }

    void send(int first, int last) {
      for (var i = first; i <= last; i++) {
        source.last.send(LiveEvent(i, position: i));
      }
    }

    setUp(() => h = Harness());

    test('gets one batch at a time, in order', () async {
      await begin(feed());
      send(1, 3);
      await h.advance(tick);
      send(4, 6);
      await h.advance(tick);
      expect(batches, [
        [1, 2, 3],
      ]);
      saves[0].complete();
      await h.advance(tick);
      expect(batches.last, [4, 5, 6]);
    });

    test('makes a source wait that can', () async {
      final topic = feed(canPause: true);
      await begin(topic);
      send(1, 3);
      await h.advance(tick);
      send(4, 14);
      expect(source.last.isPaused, isTrue);
      saves[0].complete();
      await h.advance(tick);
      expect(source.last.isPaused, isFalse);
      expect(batches.last, [for (var i = 4; i <= 14; i++) i]);
      expect(h.hub.stats[topic.key]!.gaps, 0);
    });

    test('gets a repeat from the last batch if a source cannot wait', () async {
      await begin(feed(canResume: true));
      send(1, 3);
      await h.advance(tick);
      send(4, 14);
      await settle();
      expect(source.connections, hasLength(2));
      expect(source.last.request.after, 3);
      saves[0].complete();
      source.last.ready(resumed: true, position: 14);
      send(4, 8);
      await h.advance(tick);
      saves[1].complete();
      await h.advance(tick);
      send(9, 14);
      await h.advance(tick);
      expect(batches.expand((batch) => batch), upTo(14));
    });

    test('loads again after a batch failed', () async {
      final topic = feed();
      await begin(topic);
      expect(reloads, 1);
      send(1, 3);
      await h.advance(tick);
      saves[0].completeError(StateError('disk full'));
      await settle();
      expect(h.hub.peek(topic).isCurrent, isFalse);
      expect(h.hub.peek(topic).failure, isA<FetchFailure>());
      await h.advance(const Duration(seconds: 1));
      expect(reloads, 2);
    });
  });
}
