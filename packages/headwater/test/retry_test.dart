import 'dart:async';

import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  test('a temporary failure is retried up to three tries', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final read = h.client.fetch(query(source));
    await settle();
    await source.fail(0, unavailable);
    expect(source.calls, hasLength(1), reason: 'waits before trying again');
    await h.advance(const Duration(milliseconds: 250));
    await source.fail(1, offline);
    await h.advance(const Duration(milliseconds: 500));
    expect(source.calls.map((c) => c.context.attempt), [1, 2, 3]);
    expect(
      source.calls.map((c) => c.context.operationId).toSet(),
      hasLength(1),
    );
    expect(h.observer.count(DataEventKind.fetchRetryScheduled), 2);
    await source.succeed(2, 9);
    expect(await read, 9);
  });

  test('the last failure is reported when tries run out', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final read = expectLater(
      h.client.fetch(query(source)),
      throwsA(same(offline)),
    );
    for (var i = 0; i < 3; i++) {
      await settle();
      await source.fail(i, i == 2 ? offline : unavailable);
      await h.advance(const Duration(seconds: 1));
    }
    await read;
    await h.advance(const Duration(minutes: 1));
    expect(source.calls, hasLength(3));
  });

  test('lasting failures are not retried', () async {
    for (final failure in <Object>[
      const RejectedFailure(statusCode: 422),
      const DataFormatFailure(),
      const AccessFailure(AccessProblem.forbidden),
      const TransportFailure(TransportProblem.server, statusCode: 500),
      StateError('bug'),
    ]) {
      final h = Harness();
      final source = FakeSource<int>();
      final read = h.client.start(query(source));
      await settle();
      await source.fail(0, failure);
      await h.advance(const Duration(minutes: 1));
      expect(source.calls, hasLength(1), reason: '$failure');
      await expectLater(read.result, throwsA(isA<SourceFailure>()));
    }
  });

  test('a TimeoutException counts as a timeout', () async {
    final h = Harness(policy: const QueryPolicy(retry: RetryPolicy.none()));
    final source = FakeSource<int>();
    final read = h.client.start(query(source));
    await settle();
    await source.fail(0, TimeoutException('slow'));
    await expectLater(
      read.result,
      throwsA(
        isA<TransportFailure>().having(
          (f) => f.problem,
          'problem',
          TransportProblem.timeout,
        ),
      ),
    );
  });

  test('the wait the server asked for is respected', () async {
    final h = Harness();
    final source = FakeSource<int>();
    h.client.watch(query(source)).listen((_) {});
    await settle();
    await source.fail(
      0,
      const TransportFailure(
        TransportProblem.rateLimited,
        retryAfter: Duration(seconds: 10),
      ),
    );
    h.client.revalidate();
    await h.advance(const Duration(milliseconds: 9999));
    expect(source.calls, hasLength(1));
    await h.advance(const Duration(milliseconds: 1));
    expect(source.calls, hasLength(2));
  });

  test('a wait longer than the time left fails now', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final read = h.client.start(query(source));
    await settle();
    await source.fail(
      0,
      const TransportFailure(
        TransportProblem.rateLimited,
        retryAfter: Duration(minutes: 5),
      ),
    );
    await expectLater(read.result, throwsA(isA<TransportFailure>()));
  });

  test('the deadline covers waiting, trying and retrying', () async {
    final h = Harness(maxReads: 1);
    final source = FakeSource<int>();
    final slow = h.client.start(query(source, key: ['slow']));
    final queued = h.client.start(query(source, key: ['queued']));
    await h.advance(const Duration(seconds: 29));
    expect(h.client.stats.reads, 2);
    await h.advance(const Duration(seconds: 1));
    final timedOut = throwsA(
      isA<TransportFailure>().having(
        (f) => f.problem,
        'problem',
        TransportProblem.timeout,
      ),
    );
    await expectLater(slow.result, timedOut);
    await expectLater(queued.result, timedOut);
    expect(source.calls.single.isCancelled, isTrue);
    await source.succeed(0, 1);
    expect(h.client.peek(query(source, key: ['slow'])).hasValue, isFalse);
    expect(h.observer.count(DataEventKind.lateResultDiscarded), 1);
  });

  test('cancelling during the wait stops the retry', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final read = h.client.start(query(source));
    await settle();
    await source.fail(0, offline);
    read.cancel();
    await h.advance(const Duration(minutes: 1));
    expect(source.calls, hasLength(1));
    expect(h.clock.activeTimers, 0);
  });

  test('a waiting retry does not hold a place', () async {
    final h = Harness(maxReads: 1);
    final source = FakeSource<int>();
    h.client.start(query(source, key: ['a']));
    await settle();
    await source.fail(0, offline);
    h.client.start(query(source, key: ['b']));
    await settle();
    expect(source.calls, hasLength(2));
  });

  test('delays are random, growing and capped', () async {
    // A long base makes the whole schedule visible.
    const policy = QueryPolicy(
      timeout: Duration(hours: 1),
      retry: RetryPolicy(
        maxAttempts: 9,
        baseDelay: Duration(seconds: 1),
        maxDelay: Duration(seconds: 4),
      ),
    );
    final h = Harness(policy: policy);
    final source = FakeSource<int>();
    h.client.start(query(source));
    await settle();
    final waits = <int>[];
    for (var i = 0; i < 8; i++) {
      await source.fail(i, offline);
      final from = h.clock.elapsed();
      while (source.calls.length == i + 1) {
        await h.advance(const Duration(milliseconds: 10));
      }
      waits.add((h.clock.elapsed() - from).inMilliseconds);
    }
    expect(waits.toSet().length, greaterThan(4));
    expect(waits[0], lessThanOrEqualTo(1010));
    expect(waits[1], lessThanOrEqualTo(2010));
    expect(waits, everyElement(lessThanOrEqualTo(4010)));
  });

  group('signing in again', () {
    test('happens once for many requests, which are then sent again', () async {
      final asked = <DataScope>[];
      final done = Completer<bool>();
      final h = Harness(
        onUnauthenticated: (scope) {
          asked.add(scope);
          return done.future;
        },
      );
      final source = FakeSource<int>();
      final reads = [
        for (var i = 0; i < 3; i++) h.client.fetch(query(source, key: [i])),
      ];
      await settle();
      await source.fail(0, signedOut);
      await source.fail(1, signedOut);
      final later = h.client.fetch(query(source, key: ['later']));
      await settle();
      expect(asked, [alice]);
      expect(source.calls, hasLength(3), reason: 'new requests wait');

      done.complete(true);
      await settle();
      expect(source.calls, hasLength(6));
      // This one was sent before signing in, so it only needs another try.
      await source.fail(2, signedOut);
      expect(source.calls, hasLength(7));
      for (var i = 3; i < 7; i++) {
        await source.succeed(i, i);
      }
      await Future.wait([...reads, later]);
      expect(asked, hasLength(1));
    });

    test('a refusal fails the read, hides the data and is final', () async {
      var asked = 0;
      final h = Harness(
        onUnauthenticated: (_) async {
          asked++;
          throw StateError('no refresh token');
        },
      );
      final source = FakeSource<int>();
      final item = query(source);
      await h.load(source, item, 1);
      for (var i = 1; i < 3; i++) {
        final read = expectLater(
          h.client.refresh(item),
          throwsA(isA<AccessFailure>()),
        );
        await settle();
        await source.fail(i, signedOut);
        await read;
      }
      expect(asked, 1);
      expect(h.client.peek(item).hasValue, isFalse);

      await h.client.changeScope(alice);
      final read = h.client.start(item);
      await settle();
      await source.fail(3, signedOut);
      await expectLater(read.result, throwsA(isA<AccessFailure>()));
      expect(asked, 2, reason: 'a new session may ask again');
    });

    test('a second denial is not asked about again', () async {
      final h = Harness(onUnauthenticated: (_) async => true);
      final source = FakeSource<int>();
      final read = h.client.start(query(source));
      await settle();
      await source.fail(0, signedOut);
      await source.fail(1, signedOut);
      await expectLater(read.result, throwsA(isA<AccessFailure>()));
      expect(source.calls, hasLength(2));
    });

    test('a sign-in that never ends does not block forever', () async {
      final h = Harness(onUnauthenticated: (_) => Completer<bool>().future);
      final source = FakeSource<int>();
      final read = h.client.start(query(source));
      await settle();
      await source.fail(0, signedOut);
      await h.advance(const Duration(seconds: 30));
      await expectLater(read.result, throwsA(isA<TransportFailure>()));
    });
  });

  test('losing permission hides only that data', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final secret = query(source, key: ['secret']);
    final other = query(source, key: ['other']);
    await h.load(source, secret, 1);
    await h.load(source, other, 2);
    final seen = <DataSnapshot<int>>[];
    final subscription = h.client.watch(secret).listen(seen.add);
    final refresh = h.client.refresh(secret)..ignore();
    await settle();
    await source.fail(2, const AccessFailure(AccessProblem.forbidden));
    await expectLater(refresh, throwsA(isA<AccessFailure>()));
    expect(seen.last.hasValue, isFalse);
    expect(seen.last.failure, isA<AccessFailure>());
    expect(h.client.peek(other).valueOrNull, 2);
    await subscription.cancel();
  });

  test('a failure reaches a caller in another error zone', () async {
    final h = Harness();
    final source = FakeSource<int>();
    final item = query(source);
    final unhandled = <Object>[];
    runZonedGuarded(
      () => h.client.start(item),
      (error, _) => unhandled.add(error),
    );
    final outside = expectLater(
      h.client.fetch(item),
      throwsA(isA<RejectedFailure>()),
    );
    await settle();
    await source.fail(0, const RejectedFailure());
    await outside;
    expect(unhandled, isEmpty);
  });
}
