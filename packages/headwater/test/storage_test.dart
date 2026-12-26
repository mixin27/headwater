import 'dart:async';

import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _policy = QueryPolicy(
  staleTime: Duration(seconds: 10),
  maxAge: Duration(hours: 1),
  retry: RetryPolicy.none(),
);

final _codec = JsonValueCodec<String>(
  schema: 'text',
  toJson: (text) => text == 'unsavable' ? Object() : text,
  fromJson: (json) => json! as String,
);

void main() {
  late MemoryCacheStore store;
  late FakeClock clock;
  late FakeSource<String> source;
  late DataQuery<String> item;

  setUp(() {
    store = MemoryCacheStore();
    clock = FakeClock();
    source = FakeSource();
    item = query(source, codec: _codec, tags: {'items'});
  });

  /// A client that starts with an empty memory, like an app after a restart.
  Harness start({DataScope scope = alice}) =>
      Harness(policy: _policy, store: store, clock: clock, scope: scope);

  /// Saves [value] with one client and closes it.
  Future<void> save(
    String value, {
    ResponseInfo info = const ResponseInfo(),
  }) async {
    final h = start();
    await h.loadWith(source, item, Fetched(value, info: info));
    await h.client.close();
    source.calls.clear();
    store.calls.clear();
  }

  group('after a restart', () {
    test('a fresh value needs no request', () async {
      await save('saved');
      final h = start();
      expect(await h.client.fetch(item), 'saved');
      expect(source.calls, isEmpty);
      expect(h.observer.count(DataEventKind.restored), 1);
      await h.client.fetch(item);
      expect(store.calls, ['read'], reason: 'the second read uses memory');
    });

    test('a watcher sees loading, the saved value, then the new one', () async {
      await save('saved');
      clock.advance(const Duration(minutes: 5));
      final h = start();
      final seen = <String>[];
      final subscription = h.client.watch(item).listen((s) {
        seen.add('${s.valueOrNull} ${s.freshness.name} ${s.activity.name}');
      });
      await settle();
      await source.succeed(0, 'new');
      expect(seen, [
        'null none fetching',
        'saved stale fetching',
        'new fresh idle',
      ]);
      await subscription.cancel();
    });

    test('the time spent closed counts toward both limits', () async {
      await save('saved');
      clock.advance(const Duration(minutes: 59, seconds: 59));
      final usable = start();
      expect(
        await usable.client.fetch(item, mode: ReadMode.cacheOnly),
        'saved',
      );
      expect(usable.client.peek(item).isStale, isTrue);
      expect(usable.client.peek(item).validatedAt, DateTime.utc(2026));
      await usable.client.close();
      clock.advance(const Duration(seconds: 1));
      await expectLater(
        start().client.fetch(item, mode: ReadMode.cacheOnly),
        throwsA(isA<CacheMissFailure>()),
      );
    });

    test('a clock that was moved back makes the value stale', () async {
      await save('saved');
      clock.shiftWallClock(const Duration(days: -2));
      final h = start();
      expect(await h.client.fetch(item, mode: ReadMode.cacheOnly), 'saved');
      expect(h.client.peek(item).isStale, isTrue);
    });

    test('every mode treats a saved value like one in memory', () async {
      const expected = {
        ReadMode.cacheOnly: ('saved', 0),
        ReadMode.cacheFirst: ('saved', 0),
        ReadMode.networkFirst: ('new', 1),
        ReadMode.networkOnly: ('new', 1),
        ReadMode.staleWhileRevalidate: ('saved', 0),
        ReadMode.cacheAndNetwork: ('saved', 1),
        ReadMode.noStore: ('new', 1),
      };
      for (final MapEntry(key: mode, value: (result, requests))
          in expected.entries) {
        store = MemoryCacheStore();
        source = FakeSource();
        item = query(source, codec: _codec);
        await save('saved');
        final h = start();
        final read = h.client.fetch(item, mode: mode);
        await settle();
        expect(source.calls, hasLength(requests), reason: mode.name);
        if (requests == 1) await source.succeed(0, 'new');
        expect(await read, result, reason: mode.name);
        await h.client.close();
      }
    });

    test('networkFirst falls back to the saved value offline', () async {
      await save('saved');
      final h = start();
      final read = h.client.fetch(item, mode: ReadMode.networkFirst);
      await settle();
      await source.fail(0, offline);
      expect(await read, 'saved');
    });

    test('the server can confirm the saved value', () async {
      const validators = Validators(etag: '"1"');
      await save('saved', info: const ResponseInfo(validators: validators));
      clock.advance(const Duration(minutes: 30));
      final h = start();
      final read = h.client.refresh(item);
      await settle();
      expect(source.calls.single.context.validators?.etag, '"1"');
      await source.finish(0, const NotModified());
      expect(await read, 'saved');
      await h.client.close();
      // The confirmation was saved as well.
      clock.advance(const Duration(minutes: 45));
      expect(
        await start().client.fetch(item, mode: ReadMode.cacheOnly),
        'saved',
      );
    });

    test('a prefetch does not reload a fresh value', () async {
      await save('saved');
      final outcome = await start().client.prefetch(item).outcome;
      expect(outcome, PrefetchOutcome.alreadyFresh);
      expect(source.calls, isEmpty);
    });

    test('invalidated and removed values stay that way', () async {
      final key = item.key;
      final changes = <void Function(DataClient)>[
        (c) => c.invalidate(key),
        (c) => c.invalidateTags({'items'}),
        (c) => c.evict(key),
      ];
      for (final (i, change) in changes.indexed) {
        await save('saved');
        // This client never read the value, so only the disk has it.
        final h = start();
        change(h.client);
        await h.client.close();
        final stored = store.peek(alice, key);
        i == 2
            ? expect(stored, isNull)
            : expect(stored!.invalidated, isTrue, reason: '$i');
      }
    });

    test('a write marks saved values as out of date', () async {
      await save('saved');
      final h = start();
      final outcome = await h.client
          .mutate(
            DataMutation<int, int>(
              send: (input, _) async => input,
              invalidatesTags: const {'items'},
            ),
            1,
          )
          .outcome;
      expect(outcome, isA<MutationConfirmed<int>>());
      expect(await h.client.fetch(item), 'saved');
      expect(h.client.peek(item).isStale, isTrue);
      await settle();
      await source.succeed(0, 'new');
    });

    test('a write that was on its way when the app closed does too', () async {
      await save('saved');
      final h = start();
      final reply = Completer<int>();
      final handle = h.client.mutate(
        DataMutation<int, int>(
          send: (_, _) => reply.future,
          invalidatesTags: const {'items'},
        ),
        1,
      );
      await settle();
      await h.client.close();
      expect(await handle.outcome, isA<MutationUncertain<int>>());
      expect(store.peek(alice, item.key)!.invalidated, isTrue);
    });
  });

  group('what is saved', () {
    test('nothing without a codec', () async {
      final h = start();
      await h.load(source, query(source), 'value');
      await h.client.close();
      expect(store.length, 0);
      expect(store.calls, isEmpty);
    });

    test('nothing the server said not to store', () async {
      await save('saved');
      final h = start();
      await h.loadWith(
        source,
        item,
        const Fetched('secret', info: ResponseInfo(storable: false)),
      );
      await h.client
          .fetch(item, mode: ReadMode.cacheOnly)
          .then((_) {}, onError: (_) {});
      await h.client.close();
      expect(store.length, 0, reason: 'the older copy is removed too');
    });

    test('nothing after access was denied', () async {
      await save('saved');
      final h = start();
      final read = h.client.start(item, mode: ReadMode.networkOnly);
      await settle();
      await source.fail(0, const AccessFailure(AccessProblem.forbidden));
      await expectLater(read.result, throwsA(isA<AccessFailure>()));
      await h.client.close();
      expect(store.length, 0);
    });

    test('expired values are cleaned up', () async {
      await save('saved');
      clock.advance(const Duration(hours: 2));
      final h = start();
      await h.load(source, query(source, key: ['b'], codec: _codec), 'new');
      await h.client.close();
      expect(store.peek(alice, item.key), isNull);
      expect(store.length, 1);
    });
  });

  group('changing scope', () {
    test('removes the old values from disk before it completes', () async {
      await save('saved');
      final h = start();
      await h.client.changeScope(bob);
      expect(store.length, 0);
      await expectLater(
        h.client.fetch(item, mode: ReadMode.cacheOnly),
        throwsA(isA<CacheMissFailure>()),
      );
    });

    test('a write that is still queued cannot bring data back', () async {
      final h = start();
      store.gate = Completer();
      final read = h.client.fetch(item, mode: ReadMode.networkOnly);
      // The disk is slow, so the read gives up on it.
      await h.advance(const Duration(seconds: 2));
      store.gate!.complete();
      store.gate = null;
      await settle();
      store.gate = Completer();
      await source.succeed(0, 'secret');
      await read;
      final changed = h.client.changeScope(bob);
      await settle();
      expect(store.calls.last, 'write', reason: 'the write is on its way');
      store.gate!.complete();
      await changed;
      expect(store.length, 0);
    });

    test('a saved value that is being read is not shown to anyone', () async {
      await save('saved');
      final h = start();
      store.gate = Completer();
      final read = expectLater(
        h.client.fetch(item),
        throwsA(isA<ScopeChangedFailure>()),
      );
      await settle();
      final changed = h.client.changeScope(bob);
      await read;
      store.gate!.complete();
      await changed;
      expect(h.client.peek(item).hasValue, isFalse);
    });

    test('keeps values that are not purged', () async {
      await save('saved');
      final h = start();
      await h.client.changeScope(bob, purge: false);
      await expectLater(
        h.client.fetch(item, mode: ReadMode.cacheOnly),
        throwsA(isA<CacheMissFailure>()),
      );
      await h.client.changeScope(alice, purge: false);
      expect(await h.client.fetch(item), 'saved');
    });

    test('reports when old values may be left', () async {
      final failing = start();
      store.failure = StateError('disk');
      await expectLater(
        failing.client.changeScope(bob),
        throwsA(isA<StorageFailure>()),
      );
      expect(failing.client.scope, bob, reason: 'the switch still happened');

      store
        ..failure = null
        ..gate = Completer();
      final hanging = start();
      final changed = expectLater(
        hanging.client.changeScope(bob),
        throwsA(isA<StorageFailure>()),
      );
      await hanging.advance(const Duration(seconds: 2));
      await changed;
      store.gate!.complete();
    });
  });

  group('while the disk is read', () {
    test('readers share one read and one request', () async {
      final h = start();
      final reads = [for (var i = 0; i < 3; i++) h.client.fetch(item)];
      final cancelled = h.client.start(item)..cancel();
      await expectLater(cancelled.result, throwsA(isA<CancelledFailure>()));
      await settle();
      expect(store.calls, ['read']);
      expect(source.calls, hasLength(1));
      await source.succeed(0, 'new');
      expect(await Future.wait(reads), ['new', 'new', 'new']);
    });

    test('an invalidation makes the found value stale', () async {
      await save('saved');
      final h = start();
      store.gate = Completer();
      final read = h.client.fetch(item);
      h.client.invalidate(item.key);
      store.gate!.complete();
      expect(await read, 'saved');
      await settle();
      expect(source.calls, hasLength(1));
      await source.succeed(0, 'new');
    });

    test('an eviction ignores the found value', () async {
      await save('saved');
      final h = start();
      store.gate = Completer();
      final read = h.client.fetch(item);
      await settle();
      h.client.evict(item.key);
      store.gate!.complete();
      await settle();
      await source.succeed(0, 'new');
      expect(await read, 'new');
      expect(h.client.peek(item).valueOrNull, 'new');
    });

    test('a fetcher that needs a saved query does not block', () async {
      await save('saved');
      final h = Harness(maxReads: 1, store: store, clock: clock);
      final parent = DataQuery<String>(
        key: QueryKey(['parent']),
        fetcher: (_) async => 'got ${await h.client.fetch(item)}',
      );
      expect(await h.client.fetch(parent), 'got saved');
    });
  });

  group('when the disk has a problem', () {
    test('values that do not fit are removed and loaded again', () async {
      await save('saved');
      final good = store.peek(alice, item.key)!;
      StoredValue changed({String? data, String? schema, int? version}) =>
          StoredValue(
            data: data ?? good.data,
            schema: schema ?? good.schema,
            version: version ?? good.version,
            validatedAt: good.validatedAt,
            expiresAt: good.expiresAt,
          );
      for (final bad in [
        changed(data: '"sav'),
        changed(data: '7'),
        changed(schema: 'other'),
        changed(version: 2),
        changed(version: 0),
      ]) {
        store.put(alice, item.key, bad);
        final h = start();
        final read = h.client.fetch(item);
        await settle();
        expect(store.peek(alice, item.key), isNull);
        await source.succeed(source.calls.length - 1, 'new');
        expect(await read, 'new');
        expect(h.observer.count(DataEventKind.storageFailed), 1);
        await h.client.close();
      }
    });

    test('older versions can be upgraded', () async {
      await save('saved');
      final newer = query(
        source,
        codec: JsonValueCodec<String>(
          schema: 'text',
          version: 2,
          toJson: (text) => {'text': text},
          fromJson: (json) =>
              (json! as Map<String, Object?>)['text']! as String,
          upgrade: (json, from) => {'text': '$json from $from'},
        ),
      );
      expect(await start().client.fetch(newer), 'saved from 1');
    });

    test('reads and writes go on without it', () async {
      store.failure = StateError('disk full');
      final h = start();
      await h.load(source, item, 'value');
      expect(await h.client.fetch(item), 'value');
      expect(
        h.observer.count(DataEventKind.storageFailed),
        3,
        reason: 'the read, the write and the clean-up',
      );
      store.failure = null;
      await h.load(source, item, 'again');
      await h.client.close();
      expect(store.peek(alice, item.key)!.data, '"again"');
    });

    test('a value that cannot be encoded stays in memory', () async {
      await save('older');
      final h = start();
      await h.load(source, item, 'unsavable');
      expect(await h.client.fetch(item), 'unsavable');
      expect(store.length, 0, reason: 'the older copy must not come back');
      expect(h.observer.count(DataEventKind.storageFailed), 1);
    });

    test('a write that is skipped removes the older copy', () async {
      await save('older');
      final h = start();
      expect(await h.client.fetch(item), 'older');
      store.gate = Completer();
      h.client.invalidate(item.key);
      await h.advance(const Duration(seconds: 2));
      for (final value in ['newer', 'newest']) {
        await h.load(source, item, value);
      }
      store.gate!.complete();
      await settle();
      expect(store.length, 0);
      expect(store.calls.where((call) => call == 'remove'), hasLength(1));
      await h.load(source, item, 'saved again');
      await h.client.close();
      expect(store.peek(alice, item.key)!.data, '"saved again"');
    });

    test('a disk that hangs costs one wait, not one for each read', () async {
      store.gate = Completer();
      final h = start();
      h.client.start(item);
      await h.advance(const Duration(milliseconds: 1999));
      expect(source.calls, isEmpty);
      await h.advance(const Duration(milliseconds: 1));
      expect(source.calls, hasLength(1));
      h.client.start(query(source, key: ['other'], codec: _codec));
      await settle();
      expect(source.calls, hasLength(2));
      final closed = h.client.close();
      await h.advance(const Duration(seconds: 2));
      await closed;
      store.gate!.complete();
      await settle();
    });
  });

  test('events never contain private data', () async {
    const secret = 'S3CRET';
    final h = start(scope: const DataScope(principal: secret));
    final private = query(source, key: [secret], codec: _codec);
    await h.load(source, private, secret);
    store.failure = StateError(secret);
    h.client.evict(private.key);
    final failure = await h.client
        .changeScope(bob)
        .then<Object?>((_) => null, onError: (Object e) => e);
    await settle();
    expect(
      '$failure ${h.observer.events} ${h.client.stats}',
      isNot(contains(secret)),
    );
    store.failure = null;
  });

  group('records of the app', () {
    late _Records records;
    late DataQuery<String> owned;

    setUp(() {
      records = _Records();
      owned = query(source, owner: records);
    });

    test('are shown before and after a load', () async {
      records.rows[alice] = 'local';
      final h = start();
      final seen = <String>[];
      final subscription = h.client.watch(owned).listen((s) {
        seen.add('${s.valueOrNull} ${s.freshness.name} ${s.activity.name}');
      });
      await settle();
      await source.succeed(0, 'loaded');
      expect(records.rows[alice], 'loaded');
      records.change(alice, 'edited');
      await settle();
      expect(seen.first, 'null none fetching');
      expect(seen[1], 'local stale fetching');
      expect(seen.sublist(seen.length - 2), [
        'loaded fresh idle',
        'edited fresh idle',
      ]);
      await subscription.cancel();
      expect(store.calls, isEmpty, reason: 'there is no second copy');
    });

    test('do not expire and are not evicted', () async {
      final h = start();
      await h.load(source, owned, 'loaded');
      final subscription = h.client.watch(owned).listen((_) {});
      await h.advance(const Duration(days: 9));
      expect(h.client.peek(owned).valueOrNull, 'loaded');
      expect(h.client.peek(owned).isStale, isTrue);
      h.client.evict(owned.key);
      await settle();
      expect(h.client.peek(owned).valueOrNull, 'loaded');
      await source.succeed(1, 'new');
      expect(h.client.peek(owned).valueOrNull, 'new');
      await subscription.cancel();
    });

    test('an older read never replaces a newer one', () async {
      final h = start();
      await h.load(source, owned, 'loaded');
      final subscription = h.client.watch(owned).listen((_) {});
      records.slow = Completer();
      final slow = records.slow!;
      records.change(alice, 'first');
      await settle();
      records.slow = null;
      records.change(alice, 'second');
      await settle();
      slow.complete();
      await settle();
      expect(h.client.peek(owned).valueOrNull, 'second');
      await subscription.cancel();
    });

    test('a save that fails is reported and shows nothing new', () async {
      final h = start();
      await h.load(source, owned, 'old');
      records.failure = StateError('disk full');
      final refresh = expectLater(
        h.client.refresh(owned),
        throwsA(isA<StorageFailure>()),
      );
      await settle();
      await source.succeed(1, 'new');
      await refresh;
      expect(h.client.peek(owned).valueOrNull, 'old');
      expect(source.calls, hasLength(2), reason: 'not retried');
    });

    test('a scope change waits for a save, and starts no new one', () async {
      final h = start();
      h.client.start(owned);
      await settle();
      records.slow = Completer();
      await source.succeed(0, 'late');
      expect(records.saves, 1);
      var done = false;
      final changed = h.client.changeScope(bob).then((_) => done = true);
      await settle();
      expect(done, isFalse);
      records.slow!.complete();
      records.slow = null;
      await changed;
      records.rows.clear();
      h.client.start(owned);
      await settle();
      final left = h.client.changeScope(alice);
      await source.succeed(1, 'later');
      await left;
      expect(records.saves, 1);
      expect(records.rows, isEmpty);
    });

    test(
      'a save that waits for another is dropped when the user leaves',
      () async {
        final h = start();
        h.client.start(owned);
        await settle();
        records.slow = Completer();
        await source.succeed(0, 'first');
        h.client.invalidate(owned.key);
        await settle();
        await source.succeed(1, 'second');
        expect(records.saves, 1);
        final changed = h.client.changeScope(bob);
        records.slow!.complete();
        records.slow = null;
        await changed;
        expect(records.saves, 1);
        expect(records.rows, {alice: 'first'});
      },
    );

    test('are hidden after access is denied, until it returns', () async {
      records.rows[alice] = 'secret';
      final h = start();
      for (var i = 0; i < 2; i++) {
        final read = h.client.start(owned, mode: ReadMode.networkOnly);
        await settle();
        expect(
          h.client.peek(owned).hasValue,
          i == 0,
          reason: 'hidden from the second read on',
        );
        await source.fail(i, const AccessFailure(AccessProblem.forbidden));
        await expectLater(read.result, throwsA(isA<AccessFailure>()));
      }
      await h.load(source, owned, 'allowed');
      expect(h.client.peek(owned).valueOrNull, 'allowed');
    });

    test('no listener is left behind', () async {
      final h = start();
      for (var i = 0; i < 5; i++) {
        final subscription = h.client.watch(owned).listen((_) {});
        await settle();
        if (i == 0) await source.succeed(0, 'loaded');
        await subscription.cancel();
      }
      expect(records.listeners, 1);
      await h.advance(const Duration(minutes: 6));
      expect(records.listeners, 0);
    });

    test('mixing owners and codecs is refused', () async {
      final h = start();
      final refused = throwsA(isA<ConfigurationFailure>());
      await expectLater(
        h.client.fetch(query(source, codec: _codec, owner: records)),
        refused,
      );
      h.client.start(owned);
      await expectLater(h.client.fetch(query(source)), refused);
    });
  });
}

/// Records in memory that report their changes.
final class _Records implements RecordOwner<String> {
  final Map<DataScope, String> rows = {};
  final StreamController<void> _changes = StreamController.broadcast(
    sync: true,
  );
  Completer<void>? slow;
  Object? failure;
  int saves = 0;
  int listeners = 0;

  void change(DataScope scope, String value) {
    rows[scope] = value;
    _changes.add(null);
  }

  @override
  Future<DataValue<String>> read(DataScope scope) async {
    final found = rows[scope];
    await slow?.future;
    return found == null ? const Absent() : Present(found);
  }

  @override
  Future<void> save(DataScope scope, String value) async {
    saves++;
    await slow?.future;
    if (failure case final failure?) throw StateError('$failure');
    change(scope, value);
  }

  @override
  Stream<void> changes(DataScope scope) => Stream.multi((controller) {
    listeners++;
    final subscription = _changes.stream.listen(controller.add);
    controller.onCancel = () {
      listeners--;
      return subscription.cancel();
    };
  });
}
