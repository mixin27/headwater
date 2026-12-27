import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _patient = QueryPolicy(
  timeout: Duration(days: 1),
  retry: RetryPolicy.none(),
);
const _busy = TransportFailure(TransportProblem.rateLimited);

void main() {
  late Harness h;
  late FakeSource<int> source;
  var next = 0;
  setUp(() {
    h = Harness(policy: _patient, adapts: true);
    source = FakeSource<int>();
    next = 0;
  });

  void ask(int count, {String? group = 'shop'}) {
    for (var i = 0; i < count; i++) {
      h.client.fetch(query(source, key: [next++], group: group)).ignore();
    }
  }

  Future<List<Map<String, Object>>> limits() async => (await h.client.inspect())
      .singleWhere((part) => part.name == 'limits')
      .items;

  List<int?> changes() => [
    for (final event in h.observer.events)
      if (event.kind == DataEventKind.limitChanged) event.count,
  ];

  test('halves once for requests that were sent together', () async {
    ask(12);
    await settle();
    expect(source.openCalls, 4);
    for (var i = 0; i < 4; i++) {
      await source.fail(i, _busy);
    }
    await settle();
    expect(source.openCalls, 2);
    expect(changes(), [2]);
    // Those were sent with the lower limit, so they say something new.
    await source.fail(4, unavailable);
    await settle();
    expect(source.openCalls, 1);
    expect(changes(), [2, 1]);
    // It never stops completely.
    for (var i = 5; i < 12; i++) {
      expect(source.openCalls, 1);
      await source.fail(i, _busy);
      await settle();
    }
    expect(changes(), [2, 1]);
  });

  test('grows again with successes, up to the most allowed', () async {
    ask(40);
    await settle();
    for (var i = 0; i < 4; i++) {
      await source.fail(i, _busy);
    }
    var call = 4;
    var rounds = 0;
    while (source.openCalls > 0 && source.openCalls < 4) {
      final open = source.openCalls;
      for (var i = 0; i < open; i++) {
        await source.succeed(call++, 1);
      }
      rounds++;
      await settle();
    }
    expect(source.openCalls, 4);
    expect(rounds, inInclusiveRange(2, 4));
    while (source.openCalls > 0) {
      expect(source.openCalls, lessThanOrEqualTo(4));
      await source.succeed(call++, 1);
      await settle();
    }
    expect(await limits(), isEmpty);
  });

  test('sends nothing to a server that asked to wait', () async {
    ask(6);
    ask(1, group: 'other');
    await settle();
    await source.fail(
      0,
      const TransportFailure(
        TransportProblem.rateLimited,
        retryAfter: Duration(seconds: 5),
      ),
    );
    for (var i = 1; i < 5; i++) {
      await source.succeed(i, 1);
    }
    ask(1, group: 'other');
    await h.advance(const Duration(seconds: 4));
    expect(source.openCalls, 1, reason: 'only the other group');
    expect((await limits()).single, {
      'group': 1,
      'places': 2,
      'most': 4,
      'pausedMs': 1000,
    });
    await h.advance(const Duration(seconds: 1));
    expect(source.openCalls, 3);
    for (var i = 5; i < source.calls.length; i++) {
      await source.succeed(i, 1);
    }
  });

  test('does not wait for hours', () async {
    ask(2);
    await settle();
    await source.fail(
      0,
      const TransportFailure(
        TransportProblem.rateLimited,
        retryAfter: Duration(hours: 3),
      ),
    );
    ask(1);
    await h.advance(const Duration(seconds: 29));
    expect(source.calls, hasLength(2));
    await h.advance(const Duration(seconds: 1));
    expect(source.calls, hasLength(3));
    await source.succeed(1, 1);
    await source.succeed(2, 1);
  });

  test('other problems change nothing', () async {
    ask(8);
    await settle();
    await source.fail(0, offline);
    await source.fail(1, const TransportFailure(TransportProblem.timeout));
    await source.fail(2, const RejectedFailure());
    await source.fail(
      3,
      const TransportFailure(TransportProblem.server, statusCode: 500),
    );
    await settle();
    expect(source.openCalls, 4);
    expect(changes(), isEmpty);
    for (var i = 4; i < 8; i++) {
      await source.succeed(i, 1);
    }
  });

  test('a client that closes does not wait any longer', () async {
    ask(1);
    await settle();
    await source.fail(
      0,
      const TransportFailure(
        TransportProblem.rateLimited,
        retryAfter: Duration(seconds: 5),
      ),
    );
    expect(h.clock.activeTimers, isPositive);
    // The end of the test checks that no timer is left.
  });

  test('is off by default', () async {
    expect(const ClientConfig().adaptsToServer, isFalse);
    h = Harness(policy: _patient);
    ask(8);
    await settle();
    for (var i = 0; i < 4; i++) {
      await source.fail(i, _busy);
    }
    await settle();
    expect(source.openCalls, 4);
    for (var i = 4; i < 8; i++) {
      await source.succeed(i, 1);
    }
  });
}
