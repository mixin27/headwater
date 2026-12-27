import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late Harness h;
  late FakeSource<String> source;
  late DataQuery<String> item;

  setUp(() {
    h = Harness();
    source = FakeSource();
    item = query(source);
  });

  Future<void> load(String value) async {
    final read = h.client.refresh(item);
    await settle();
    await source.succeed(source.calls.length - 1, value);
    await read;
  }

  group('invalidate', () {
    test('moves waiting readers to one replacement request', () async {
      final reads = [h.client.fetch(item), h.client.fetch(item)];
      await settle();
      h.client.invalidate(item.key);
      await settle();
      expect(source.calls, hasLength(2));
      expect(source.calls[0].isCancelled, isTrue);

      await source.succeed(1, 'new');
      await source.succeed(0, 'old');
      expect(await Future.wait(reads), ['new', 'new']);
      expect(h.client.peek(item).valueOrNull, 'new');
    });

    test('the old request failing late does not affect readers', () async {
      final read = h.client.fetch(item);
      await settle();
      h.client.invalidate(item.key);
      await settle();
      await source.fail(0);
      await source.succeed(1, 'new');
      expect(await read, 'new');
      expect(h.client.peek(item).failure, isNull);
    });

    test('a burst before the request goes out costs one call', () async {
      final read = h.client.fetch(item);
      for (var i = 0; i < 5; i++) {
        h.client.invalidate(item.key);
      }
      await settle();
      expect(source.calls, hasLength(1));
      await source.succeed(0, 'v');
      expect(await read, 'v');
    });

    test('reloads watched values now and others on next read', () async {
      await load('v1');
      h.client.invalidate(item.key);
      await settle();
      expect(source.calls, hasLength(1));
      expect(h.client.peek(item).isStale, isTrue);

      final seen = <DataSnapshot<String>>[];
      final subscription = h.client.watch(item).listen(seen.add);
      await settle();
      await source.succeed(1, 'v2');
      h.client.invalidate(item.key);
      await settle();
      expect(source.calls, hasLength(3));
      expect(seen.last.valueOrNull, 'v2');
      expect(seen.last.isRefreshing, isTrue);
      await subscription.cancel();
    });

    test('stops a background refresh nobody waits for', () async {
      await load('v1');
      h.clock.advance(const Duration(minutes: 1));
      expect(await h.client.fetch(item), 'v1');
      await settle();
      h.client.invalidate(item.key);
      await source.succeed(1, 'old');
      expect(h.client.peek(item).valueOrNull, 'v1');
      expect(h.client.peek(item).isStale, isTrue);
    });

    test('can match a key prefix', () async {
      for (final id in [1, 2]) {
        await h.client.fetchOnce(
          key: QueryKey(['products', id]),
          fetcher: (_) => id,
        );
      }
      await load('v1');
      h.client.invalidate(QueryKey(['products']));
      DataSnapshot<int> product(int id) => h.client.peek(
        DataQuery(key: QueryKey(['products', id]), fetcher: (_) => id),
      );
      expect(product(1).isStale, isFalse);
      h.client.invalidate(QueryKey(['products']), exact: false);
      expect([product(1).isStale, product(2).isStale], [true, true]);
      expect(h.client.peek(item).isStale, isFalse);
    });
  });

  group('evict', () {
    test('hides the old value from watchers and reloads', () async {
      await load('v1');
      final seen = <DataSnapshot<String>>[];
      final subscription = h.client.watch(item).listen(seen.add);
      await settle();
      h.client.evict(item.key);
      await settle();
      expect(seen.last.isLoading, isTrue);
      await source.succeed(1, 'v2');
      expect(seen.map((s) => s.valueOrNull), ['v1', null, 'v2']);
      await subscription.cancel();
    });

    test('a late result does not bring the value back', () async {
      await load('v1');
      h.clock.advance(const Duration(minutes: 1));
      await h.client.fetch(item);
      await settle();
      h.client.evict(item.key);
      await source.succeed(1, 'old');
      expect(h.client.peek(item).hasValue, isFalse);
      expect(h.client.stats.toString(), Harness.empty);
    });
  });

  group('changeScope', () {
    test('ends old work and never shows its result', () async {
      await load('alice data');
      final seen = <DataSnapshot<String>>[];
      var done = false;
      h.client.watch(item).listen(seen.add, onDone: () => done = true);
      final read = expectLater(
        h.client.refresh(item),
        throwsA(isA<ScopeChangedFailure>()),
      );
      await settle();

      final change = h.client.changeScope(bob);
      expect(h.client.scope, bob, reason: 'applies before the future ends');
      expect(h.client.peek(item).hasValue, isFalse);
      await change;
      await read;
      expect(source.calls[1].isCancelled, isTrue);
      expect(seen.last.hasValue, isFalse);
      expect(seen.last.failure, isA<ScopeChangedFailure>());
      expect(done, isTrue);

      final bobRead = h.client.fetch(item);
      await settle();
      expect(source.calls[2].context.scope, bob);
      await source.succeed(1, 'late alice data');
      expect(h.client.peek(item).hasValue, isFalse);
      await source.succeed(2, 'bob data');
      expect(await bobRead, 'bob data');
    });

    test('purges by default', () async {
      await load('alice data');
      await h.client.changeScope(bob);
      await h.client.changeScope(alice);
      expect(h.client.peek(item).hasValue, isFalse);
    });

    test('can keep values for a quick switch back', () async {
      await load('alice data');
      await h.client.changeScope(bob, purge: false);
      expect(h.client.peek(item).hasValue, isFalse);
      await h.client.changeScope(alice);
      expect(h.client.peek(item).valueOrNull, 'alice data');

      await h.client.changeScope(bob, purge: false);
      h.clock.advance(const Duration(minutes: 5));
      expect(h.client.stats.queries, 0, reason: 'retention still applies');
      await h.client.changeScope(alice);
      expect(h.client.peek(item).hasValue, isFalse);
    });

    test('kept values count toward the memory limit', () async {
      final small = Harness(maxInactive: 1);
      Future<void> read(String key) =>
          small.client.fetchOnce(key: QueryKey([key]), fetcher: (_) => key);
      await read('a');
      await small.client.changeScope(bob, purge: false);
      await read('b');
      expect(small.client.stats.queries, 1);
    });

    test('the same scope restarts cleanly', () async {
      await load('v1');
      final read = expectLater(
        h.client.refresh(item),
        throwsA(isA<ScopeChangedFailure>()),
      );
      await settle();
      await h.client.changeScope(alice, purge: false);
      await read;
      expect(h.client.peek(item).valueOrNull, 'v1');
      await source.succeed(1, 'late');
      expect(h.client.peek(item).valueOrNull, 'v1');
      await h.client.changeScope(alice);
      expect(h.client.peek(item).hasValue, isFalse);
    });

    test('a stream can be listened to again for the new scope', () async {
      final stream = h.client.watch(item);
      final first = stream.listen((_) {});
      await settle();
      await h.client.changeScope(bob);
      await first.cancel();
      final seen = <DataSnapshot<String>>[];
      final second = stream.listen(seen.add);
      await settle();
      await source.succeed(1, 'bob data');
      expect(seen.last.valueOrNull, 'bob data');
      await second.cancel();
    });
  });

  group('close', () {
    test('settles readers, ends streams and rejects new calls', () async {
      final read = expectLater(
        h.client.fetch(item),
        throwsA(isA<ClosedFailure>()),
      );
      final stream = h.client.watch(item);
      final done = expectLater(stream, emitsThrough(emitsDone));
      await settle();
      await Future.wait([h.client.close(), h.client.close()]);
      await read;
      await done;
      expect(source.calls.single.isCancelled, isTrue);
      await source.succeed(0, 'late');
      expect(h.client.stats.toString(), Harness.empty);

      final closed = throwsA(isA<ClosedFailure>());
      await expectLater(h.client.fetch(item), closed);
      await expectLater(h.client.refresh(item), closed);
      expect(() => h.client.watch(item), closed);
      expect(() => h.client.peek(item), closed);
      expect(() => h.client.invalidate(item.key), closed);
      expect(() => h.client.changeScope(bob), closed);
      await expectLater(stream, emitsError(isA<ClosedFailure>()));
    });

    test('repeated use leaves nothing behind', () async {
      for (var i = 0; i < 200; i++) {
        final subscription = h.client.watch(item).listen((_) {});
        if (i.isEven) subscription.pause();
        await subscription.cancel();
      }
      await settle();
      expect(h.client.stats.toString(), Harness.empty);
      expect(h.clock.activeTimers, 0);
    });
  });

  group('invalidating again and again', () {
    test('still shows new values', () async {
      final h = Harness();
      final source = FakeSource<String>();
      final values = <String?>[];
      h.client.watch(query(source)).listen((s) => values.add(s.valueOrNull));
      await settle();
      await source.succeed(0, 'v0');
      // Faster than any request completes.
      for (var i = 0; i < 2; i++) {
        h.client.invalidate(QueryKey(const ['item']));
        await settle();
      }
      for (var i = 1; i <= 20; i++) {
        h.client.invalidate(QueryKey(const ['item']));
        await settle();
        final open = source.calls.indexWhere(
          (call) => !call.isFinished && !call.isCancelled,
        );
        await source.succeed(open, 'v$i');
      }
      expect(values.last, 'v20');
      expect(h.client.peek(query(source)).isStale, isTrue);
      await source.succeed(source.calls.length - 1, 'final');
      expect(values.last, 'final');
      expect(h.client.peek(query(source)).freshness, Freshness.fresh);
      expect(source.openCalls, 1, reason: 'only the first one was replaced');
    });

    test('a read that asked later gets a newer value', () async {
      final h = Harness();
      final source = FakeSource<String>();
      final key = QueryKey(const ['item']);
      final early = h.client.refresh(query(source));
      await settle();
      h.client.invalidate(key);
      await settle();
      h.client.invalidate(key);
      await settle();
      expect(source.calls, hasLength(2));
      final late = h.client.refresh(query(source));
      await settle();
      await source.succeed(1, 'before');
      expect(await early, 'before');
      await source.succeed(2, 'after');
      expect(await late, 'after');
    });

    test('a removed value is never shown again', () async {
      final h = Harness();
      final source = FakeSource<String>();
      final key = QueryKey(const ['item']);
      final read = h.client.refresh(query(source));
      await settle();
      h.client.invalidate(key);
      await settle();
      h.client.evict(key);
      await settle();
      await source.succeed(1, 'old');
      expect(h.client.peek(query(source)).hasValue, isFalse);
      await source.succeed(2, 'new');
      expect(await read, 'new');
    });
  });
}
