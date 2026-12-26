import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _policy = QueryPolicy(
  staleTime: Duration(seconds: 10),
  retentionTime: Duration(hours: 2),
  maxAge: Duration(minutes: 1),
);
const _tick = Duration(microseconds: 1);

void main() {
  late Harness h;
  late FakeSource<String> source;
  late DataQuery<String> item;

  setUp(() async {
    h = Harness();
    source = FakeSource();
    item = query(source, policy: _policy);
    final load = h.client.fetch(item);
    await settle();
    await source.succeed(0, 'v1');
    await load;
  });

  test('stale exactly at staleTime', () async {
    h.clock.advance(_policy.staleTime - _tick);
    expect(h.client.peek(item).freshness, Freshness.fresh);
    await h.client.fetch(item);
    await settle();
    expect(source.calls, hasLength(1));

    h.clock.advance(_tick);
    expect(h.client.peek(item).freshness, Freshness.stale);
    expect(await h.client.fetch(item), 'v1');
    await settle();
    expect(source.calls, hasLength(2));
    await source.succeed(1, 'v2');
    expect(await h.client.fetch(item), 'v2');
  });

  test('gone exactly at maxAge, even when refreshing fails', () async {
    h.clock.advance(_policy.maxAge - _tick);
    expect(h.client.peek(item).valueOrNull, 'v1');
    h.clock.advance(_tick);
    expect(h.client.peek(item).hasValue, isFalse);
    final read = expectLater(
      h.client.fetch(item),
      throwsA(isA<FetchFailure>()),
    );
    await settle();
    await source.fail(1);
    await read;
    expect(h.client.peek(item).hasValue, isFalse);
  });

  test('a watcher sees the value turn stale, then expire and reload', () async {
    final seen = <DataSnapshot<String>>[];
    final subscription = h.client.watch(item).listen(seen.add);
    await settle();
    h.clock.advance(_policy.staleTime);
    await settle();
    expect(seen.map((s) => s.freshness), [Freshness.fresh, Freshness.stale]);
    expect(source.calls, hasLength(1), reason: 'turning stale does not poll');

    h.clock.advance(_policy.maxAge - _policy.staleTime);
    await settle();
    expect(seen.last.isLoading, isTrue);
    expect(source.calls, hasLength(2));
    await source.fail(1);
    expect(seen.last.failure, isA<FetchFailure>());
    h.clock.advance(const Duration(hours: 1));
    await settle();
    expect(source.calls, hasLength(2), reason: 'a failure does not loop');
    await subscription.cancel();
  });

  test('time asleep counts, and a clock moved back does not renew', () async {
    h.clock.shiftWallClock(const Duration(seconds: 30));
    expect(h.client.peek(item).freshness, Freshness.stale);
    h.clock.shiftWallClock(const Duration(days: -2));
    expect(h.client.peek(item).freshness, Freshness.fresh);
    h.clock.advance(_policy.staleTime);
    expect(h.client.peek(item).freshness, Freshness.stale);
    h.clock.shiftWallClock(const Duration(days: 5));
    expect(h.client.peek(item).hasValue, isFalse);
  });

  test('a paused listener keeps only the newest snapshot', () async {
    final seen = <DataSnapshot<String>>[];
    final subscription = h.client.watch(item).listen(seen.add);
    await settle();
    subscription.pause();
    for (var i = 1; i <= 5; i++) {
      final refresh = h.client.refresh(item);
      await settle();
      await source.succeed(i, 'r$i');
      await refresh;
    }
    expect(seen, hasLength(1));
    subscription.resume();
    await settle();
    expect(seen.map((s) => s.valueOrNull), ['v1', 'r5']);
    await subscription.cancel();
  });

  test('unused values leave after their retention time', () async {
    const short = QueryPolicy(retentionTime: Duration(minutes: 1));
    final other = query(source, key: ['short'], policy: short);
    final load = h.client.fetch(other);
    await settle();
    await source.succeed(1, 'x');
    await load;
    final subscription = h.client.watch(other).listen((_) {});
    await settle();
    h.clock.advance(const Duration(minutes: 5));
    expect(h.client.peek(other).hasValue, isTrue, reason: 'still watched');
    await subscription.cancel();
    h.clock.advance(const Duration(minutes: 1) - _tick);
    expect(h.client.peek(other).hasValue, isTrue);
    h.clock.advance(_tick);
    expect(h.client.peek(other).hasValue, isFalse);
  });

  test('very long durations do not overflow a browser timer', () async {
    const long = QueryPolicy(
      staleTime: Duration(days: 40),
      retentionTime: Duration(days: 60),
      maxAge: Duration(days: 90),
    );
    final other = query(source, key: ['long'], policy: long);
    final load = h.client.fetch(other);
    await settle();
    await source.succeed(1, 'x');
    await load;
    h.clock.advance(const Duration(days: 59));
    expect(h.client.peek(other).hasValue, isTrue);
    h.clock.advance(const Duration(days: 1));
    expect(h.client.peek(other).hasValue, isFalse);
  });

  test('the least recently used unused value is removed first', () async {
    final small = Harness(maxInactive: 2);
    Future<void> read(String key) => small.client.fetchOnce<String>(
      key: QueryKey([key]),
      fetcher: (_) => key,
    );
    bool has(String key) => small.client
        .peek(DataQuery<String>(key: QueryKey([key]), fetcher: (_) => key))
        .hasValue;
    await read('a');
    await read('b');
    await read('a');
    await read('c');
    expect([has('a'), has('b'), has('c')], [true, false, true]);
  });

  test('contradictory policies are rejected', () async {
    for (final bad in const [
      QueryPolicy(staleTime: Duration(days: 2)),
      QueryPolicy(staleTime: Duration(seconds: -1)),
      QueryPolicy(staleTime: Duration.zero, maxAge: Duration.zero),
    ]) {
      await expectLater(
        h.client.fetch(query(source, key: ['bad'], policy: bad)),
        throwsA(isA<ConfigurationFailure>()),
      );
    }
    expect(
      () => DataClient(config: const ClientConfig(maxInactiveQueries: -1)),
      throwsA(isA<ConfigurationFailure>()),
    );
  });
}
