import 'dart:async';

import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _policy = QueryPolicy(
  staleTime: Duration(seconds: 10),
  maxAge: Duration(minutes: 1),
  retentionTime: Duration(hours: 1),
  retry: RetryPolicy.none(),
);

enum _Cached {
  nothing(null),
  fresh(Duration.zero),
  stale(Duration(seconds: 20)),
  expired(Duration(minutes: 2));

  const _Cached(this.age);
  final Duration? age;
}

void main() {
  late Harness h;
  late FakeSource<String> source;
  late DataQuery<String> item;

  Future<void> prepare(_Cached cached, [ResponseInfo? info]) async {
    h = Harness(policy: _policy);
    source = FakeSource();
    item = query(source);
    if (cached.age case final age?) {
      await h.loadWith(
        source,
        item,
        Fetched('old', info: info ?? const ResponseInfo()),
      );
      await h.advance(age);
    }
    source.calls.clear();
  }

  /// Reads once and reports what the caller got, and when.
  Future<String> read(ReadMode mode, {Object? error}) async {
    String? result;
    unawaited(
      h.client
          .fetch(item, mode: mode)
          .then<void>(
            (value) => result = value,
            onError: (Object failure) => result = '${failure.runtimeType}',
          ),
    );
    await settle();
    final before = result;
    if (source.calls.isEmpty) return '$before, no request';
    error == null
        ? await source.succeed(0, 'new')
        : await source.fail(0, error);
    return before == null ? 'waits: $result' : '$before, then request';
  }

  const miss = 'CacheMissFailure, no request';
  const waits = 'waits: new';
  const failure = 'waits: TransportFailure';

  // For each mode: nothing cached, fresh, stale, expired.
  const online = {
    ReadMode.cacheOnly: [miss, 'old, no request', 'old, no request', miss],
    ReadMode.cacheFirst: [waits, 'old, no request', waits, waits],
    ReadMode.networkFirst: [waits, waits, waits, waits],
    ReadMode.networkOnly: [waits, waits, waits, waits],
    ReadMode.staleWhileRevalidate: [
      waits,
      'old, no request',
      'old, then request',
      waits,
    ],
    ReadMode.cacheAndNetwork: [
      waits,
      'old, then request',
      'old, then request',
      waits,
    ],
    ReadMode.noStore: [waits, waits, waits, waits],
  };
  const whenOffline = {
    ReadMode.cacheFirst: [failure, 'old, no request', failure, failure],
    ReadMode.networkFirst: [failure, 'waits: old', 'waits: old', failure],
    ReadMode.networkOnly: [failure, failure, failure, failure],
    ReadMode.noStore: [failure, failure, failure, failure],
  };

  for (final mode in ReadMode.values) {
    test('${mode.name} with every cache state', () async {
      for (final cached in _Cached.values) {
        await prepare(cached);
        expect(
          await read(mode),
          online[mode]![cached.index],
          reason: cached.name,
        );
        if (whenOffline[mode] case final expected?) {
          await prepare(cached);
          expect(
            await read(mode, error: offline),
            expected[cached.index],
            reason: '${cached.name}, offline',
          );
        }
      }
    });
  }

  test('only an unreachable server allows a fallback', () async {
    await prepare(_Cached.fresh);
    expect(
      await read(
        ReadMode.networkFirst,
        error: const RejectedFailure(statusCode: 404),
      ),
      'waits: RejectedFailure',
    );
  });

  test('staleIfError lets cacheFirst fall back', () async {
    await prepare(_Cached.stale);
    final lenient = query(
      source,
      policy: const QueryPolicy(
        mode: ReadMode.cacheFirst,
        staleTime: Duration(seconds: 10),
        staleIfError: true,
        retry: RetryPolicy.none(),
      ),
    );
    final result = h.client.fetch(lenient);
    await settle();
    await source.fail(0, offline);
    expect(await result, 'old');
  });

  test('noStore shares and keeps nothing', () async {
    await prepare(_Cached.nothing);
    final reads = [
      for (var i = 0; i < 2; i++) h.client.fetch(item, mode: ReadMode.noStore),
    ];
    await settle();
    expect(source.calls, hasLength(2));
    expect(h.client.stats.reads, 2);
    await source.succeed(0, 'a');
    await source.succeed(1, 'b');
    expect(await Future.wait(reads), ['a', 'b']);
    expect(h.client.peek(item).hasValue, isFalse);

    final cancelled = h.client.start(item, mode: ReadMode.noStore);
    await settle();
    cancelled.cancel();
    await expectLater(cancelled.result, throwsA(isA<CancelledFailure>()));
    expect(source.calls[2].isCancelled, isTrue);

    final left = expectLater(
      h.client.fetch(item, mode: ReadMode.noStore),
      throwsA(isA<ScopeChangedFailure>()),
    );
    await h.client.changeScope(bob);
    await left;
  });

  test('noStore is refused where it makes no sense', () async {
    await prepare(_Cached.nothing);
    final secret = query(
      source,
      policy: const QueryPolicy(mode: ReadMode.noStore),
    );
    final refused = throwsA(isA<ConfigurationFailure>());
    await expectLater(h.client.refresh(secret), refused);
    expect(() => h.client.prefetch(secret), refused);
    await expectLater(
      h.client.watch(secret),
      emitsInOrder([emitsError(isA<ConfigurationFailure>()), emitsDone]),
    );
    expect(
      () => DataClient(
        config: const ClientConfig(
          defaultPolicy: QueryPolicy(mode: ReadMode.noStore),
        ),
      ),
      refused,
    );
    expect(source.calls, isEmpty);
  });

  group('watching', () {
    Future<List<String>> watch(ReadMode mode, {Object? error}) async {
      final seen = <String>[];
      final subscription = h.client.watch(item, mode: mode).listen((s) {
        seen.add('${s.valueOrNull} ${s.freshness.name} ${s.activity.name}');
      });
      await settle();
      if (source.calls.isNotEmpty) {
        error == null
            ? await source.succeed(0, 'new')
            : await source.fail(0, error);
      }
      await subscription.cancel();
      return seen;
    }

    test('cacheOnly never requests, but sees what others load', () async {
      await prepare(_Cached.nothing);
      final seen = <String?>[];
      final subscription = h.client
          .watch(item, mode: ReadMode.cacheOnly)
          .listen((s) => seen.add(s.valueOrNull));
      await settle();
      h.client.invalidate(item.key);
      await settle();
      expect(source.calls, isEmpty);
      await h.load(source, item, 'loaded');
      await h.advance(const Duration(hours: 2));
      expect(source.calls, hasLength(1), reason: 'expiry does not reload');
      expect(seen, [null, null, 'loaded', 'loaded', null]);
      await subscription.cancel();
    });

    test('cacheAndNetwork shows a fresh value and still reloads', () async {
      await prepare(_Cached.fresh);
      expect(await watch(ReadMode.cacheAndNetwork), [
        'old fresh fetching',
        'new fresh idle',
      ]);
    });

    test(
      'networkFirst hides the cached value until the network fails',
      () async {
        await prepare(_Cached.fresh);
        expect(await watch(ReadMode.networkFirst), [
          'null none fetching',
          'new fresh idle',
        ]);
        await prepare(_Cached.fresh);
        expect(await watch(ReadMode.networkFirst, error: offline), [
          'null none fetching',
          'old fresh idle',
        ]);
      },
    );

    test('networkOnly never shows the older value', () async {
      await prepare(_Cached.fresh);
      expect(await watch(ReadMode.networkOnly, error: offline), [
        'null none fetching',
        'null none idle',
      ]);
    });
  });

  group('what the server says about caching', () {
    test('a confirmation renews the value without replacing it', () async {
      const validators = Validators(etag: '"v1"');
      await prepare(_Cached.stale, const ResponseInfo(validators: validators));
      final revision = h.client.peek(item).revision;
      final refreshed = h.client.refresh(item);
      await settle();
      expect(source.calls.single.context.validators, same(validators));
      await source.finish(0, const NotModified());
      expect(await refreshed, 'old');
      expect(h.client.peek(item).freshness, Freshness.fresh);
      expect(h.client.peek(item).revision, revision);
    });

    test('nothing is sent to confirm a value we do not have', () async {
      await prepare(
        _Cached.expired,
        const ResponseInfo(validators: Validators(etag: '"v1"')),
      );
      final read = h.client.fetch(item);
      await settle();
      expect(source.calls.single.context.validators, isNull);
      await source.succeed(0, 'new');
      expect(await read, 'new');
    });

    test('a confirmation without a value is asked again once', () async {
      await prepare(_Cached.nothing);
      final read = h.client.fetch(item);
      await settle();
      await source.finish(0, const NotModified());
      expect(source.calls, hasLength(2));
      await source.succeed(1, 'body');
      expect(await read, 'body');

      await prepare(_Cached.nothing);
      final broken = expectLater(
        h.client.fetch(item),
        throwsA(isA<DataFormatFailure>()),
      );
      await settle();
      await source.finish(0, const NotModified());
      await source.finish(1, const NotModified());
      await broken;
    });

    test('freshFor can shorten the stale time but not extend it', () async {
      await prepare(
        _Cached.fresh,
        const ResponseInfo(freshFor: Duration(seconds: 3)),
      );
      await h.advance(const Duration(seconds: 3));
      expect(h.client.peek(item).isStale, isTrue);

      await prepare(
        _Cached.fresh,
        const ResponseInfo(freshFor: Duration(seconds: 50)),
      );
      await h.advance(const Duration(seconds: 10));
      expect(h.client.peek(item).isStale, isTrue);
    });

    test('mustRevalidate never returns an unconfirmed stale value', () async {
      const strict = ResponseInfo(mustRevalidate: true);
      await prepare(_Cached.stale, strict);
      expect(await read(ReadMode.staleWhileRevalidate), waits);
      await prepare(_Cached.stale, strict);
      expect(await read(ReadMode.networkFirst, error: offline), failure);
    });

    test('a value that may not be stored leaves when unused', () async {
      await prepare(_Cached.nothing);
      final subscription = h.client.watch(item).listen((_) {});
      await settle();
      await source.succeed(0, 'x', info: const ResponseInfo(storable: false));
      expect(h.client.peek(item).valueOrNull, 'x');
      await subscription.cancel();
      expect(h.client.peek(item).hasValue, isFalse);
    });
  });
}
