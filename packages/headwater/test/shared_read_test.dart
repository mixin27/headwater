import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  test('share, cancel one, serve warm, keep data after a failed refresh, '
      'close', () async {
    final h = Harness();
    final source = FakeSource<String>();
    final item = query(source);

    final first = h.client.start(item);
    final second = h.client.start(item);
    await settle();
    expect(source.calls, hasLength(1));

    first.cancel();
    await expectLater(first.result, throwsA(isA<CancelledFailure>()));
    expect(source.calls.single.isCancelled, isFalse);
    await source.succeed(0, 'v1');
    expect(await second.result, 'v1');

    expect(await h.client.fetch(item), 'v1');
    expect(source.calls, hasLength(1));

    h.clock.advance(const Duration(seconds: 31));
    final seen = <DataSnapshot<String>>[];
    final subscription = h.client.watch(item).listen(seen.add);
    await settle();
    expect(source.calls, hasLength(2));
    expect(seen.single.isRefreshing, isTrue);
    await source.fail(1);
    expect(seen.last.valueOrNull, 'v1');
    expect(seen.last.isStale, isTrue);
    expect(seen.last.activity, FetchActivity.idle);
    expect(seen.last.failure, isA<FetchFailure>());

    await h.client.close();
    await subscription.cancel();
    expect(h.client.stats.toString(), Harness.empty);
    expect(h.clock.activeTimers, 0);
  });

  test('1,000 cold readers share one call', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final reads = [
      for (var i = 0; i < 1000; i++) h.client.fetch(query(source)),
    ];
    await settle();
    expect(source.calls, hasLength(1));
    await source.succeed(0, 7);
    expect(await Future.wait(reads), everyElement(7));
    expect(source.calls, hasLength(1));
  });

  test('a failure reaches every waiting reader, and the next read '
      'retries', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final checks = [
      for (var i = 0; i < 3; i++)
        expectLater(
          h.client.fetch(query(source)),
          throwsA(
            isA<FetchFailure>().having((f) => f.cause, 'cause', 'failed'),
          ),
        ),
    ];
    await settle();
    await source.fail(0);
    await Future.wait(checks);
    expect(h.client.stats.toString(), Harness.empty);

    final retry = h.client.fetch(query(source));
    await settle();
    await source.succeed(1, 1);
    expect(await retry, 1);
  });

  test('cancelling every reader cancels the request once', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final a = h.client.start(query(source));
    final b = h.client.start(query(source));
    await settle();
    a.cancel();
    b
      ..cancel()
      ..cancel();
    await settle();
    expect(source.calls.single.isCancelled, isTrue);
    expect(
      h.observer.kinds.where((k) => k == DataEventKind.fetchCancelled),
      hasLength(1),
    );
    expect(h.client.stats.toString(), Harness.empty);

    await source.succeed(0, 1);
    expect(h.client.peek(query(source)).hasValue, isFalse);
    expect(h.observer.kinds.last, DataEventKind.lateResultDiscarded);
  });

  test('a read cancelled at once never reaches the source', () async {
    final h = Harness();
    final source = FakeSource<int>();
    h.client.start(query(source)).cancel();
    await settle();
    expect(source.calls, isEmpty);
  });

  test('a watcher keeps the request alive for other readers', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final subscription = h.client.watch(query(source)).listen((_) {});
    final read = h.client.start(query(source));
    await settle();
    await subscription.cancel();
    expect(source.calls.single.isCancelled, isFalse);
    read.cancel();
    expect(source.calls.single.isCancelled, isTrue);
  });

  test('a fetcher that throws synchronously becomes a failure', () async {
    final h = Harness();
    final bad = DataQuery<int>(
      key: QueryKey(['bad']),
      fetcher: (_) => throw StateError('boom'),
    );
    await expectLater(h.client.fetch(bad), throwsA(isA<FetchFailure>()));
  });

  test('a null result is cached as a value', () async {
    final h = Harness();
    final source = FakeSource<int?>();
    final read = h.client.fetch(query(source));
    await settle();
    await source.succeed(0, null);
    expect(await read, isNull);
    expect(await h.client.fetch(query(source)), isNull);
    expect(source.calls, hasLength(1));
    expect(h.client.peek(query(source)).hasValue, isTrue);
  });

  test('equal keys join and different keys do not', () async {
    final h = Harness();
    final source = FakeSource<int>();
    for (final filter in [
      {'a': 1, 'b': 2},
      {'b': 2, 'a': 1},
      {'a': 1, 'b': 3},
    ]) {
      h.client.start(query(source, key: ['items', filter]));
    }
    await settle();
    expect(source.calls, hasLength(2));
  });

  test('one key with two types is a configuration error', () async {
    final h = Harness();
    h.client.start(query(FakeSource<int>()));
    final other = query(FakeSource<num>());
    final fails = throwsA(isA<ConfigurationFailure>());
    await expectLater(h.client.fetch(other), fails);
    await expectLater(h.client.start(other).result, fails);
    await expectLater(h.client.refresh(other), fails);
    expect(() => h.client.peek(other), fails);
    await expectLater(
      h.client.watch(other),
      emitsInOrder([emitsError(isA<ConfigurationFailure>()), emitsDone]),
    );
  });

  test('refresh ignores freshness, joins, and can supersede', () async {
    final h = Harness();
    final source = FakeSource<String>();
    final item = query(source);
    final load = h.client.fetch(item);
    await settle();
    await source.succeed(0, 'v1');
    await load;

    final joined = [h.client.refresh(item), h.client.refresh(item)];
    await settle();
    expect(source.calls, hasLength(2));
    final forced = h.client.refresh(item, supersede: true);
    await settle();
    expect(source.calls, hasLength(3));
    expect(source.calls[1].isCancelled, isTrue);
    await source.succeed(1, 'old');
    expect(h.client.peek(item).valueOrNull, 'v1');
    await source.succeed(2, 'v3');
    expect(await Future.wait([...joined, forced]), everyElement('v3'));

    final failing = expectLater(
      h.client.refresh(item),
      throwsA(isA<FetchFailure>()),
    );
    await settle();
    await source.fail(3);
    await failing;
    expect(h.client.peek(item).valueOrNull, 'v3');
  });

  test('events follow a request without a false join', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final read = h.client.refresh(query(source));
    await settle();
    await source.succeed(0, 1);
    await read;
    await h.client.fetch(query(source));
    await settle();
    expect(h.observer.kinds, [
      DataEventKind.fetchStarted,
      DataEventKind.fetchSent,
      DataEventKind.fetchSucceeded,
      DataEventKind.cacheHit,
    ]);
  });

  test('a throwing observer changes nothing, and can be removed', () async {
    final h = Harness();
    final bad = _ThrowingObserver();
    h.client.addObserver(bad);
    expect(
      await h.client.fetchOnce(key: QueryKey(['a']), fetcher: (_) => 1),
      1,
    );
    await settle();
    final calls = bad.calls;
    expect(calls, greaterThan(0));
    h.client.removeObserver(bad);
    await h.client.fetchOnce(key: QueryKey(['b']), fetcher: (_) => 1);
    await settle();
    expect(bad.calls, calls);
  });
}

class _ThrowingObserver implements DataObserver {
  int calls = 0;

  @override
  void onEvent(DataEvent event) {
    calls++;
    throw StateError('observer');
  }
}
