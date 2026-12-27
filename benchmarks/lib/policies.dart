import 'dart:async';
import 'dart:math';

import 'package:headwater/headwater.dart';
import 'package:headwater_core/testing.dart';

import 'report.dart';

/// Replays the same reads with and without each optional policy.
Future<Report> measurePolicies({int reads = 60000, int requests = 400}) async {
  final report = Report();
  await _eviction(report, reads);
  await _server(report, requests);
  return report;
}

/// Which products someone opens. Products are numbered by popularity.
final class _Reader {
  _Reader(this.random, {required this.products}) {
    var sum = 0.0;
    for (var i = 1; i <= products; i++) {
      _shares.add(sum += 1 / i);
    }
  }

  final Random random;
  final int products;
  final List<double> _shares = [];

  int popular() {
    final wanted = random.nextDouble() * _shares.last;
    var low = 0;
    var high = products - 1;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      _shares[middle] < wanted ? low = middle + 1 : high = middle;
    }
    return low;
  }
}

List<int> _popular(int reads, int seed) {
  final reader = _Reader(Random(seed), products: 5000);
  return [for (var i = 0; i < reads; i++) reader.popular()];
}

/// Someone scrolls through 400 products after every 600 reads.
List<int> _scrolling(int reads, int seed) {
  final random = Random(seed);
  final reader = _Reader(random, products: 5000);
  final result = <int>[];
  while (result.length < reads) {
    for (var i = 0; i < 600; i++) {
      result.add(reader.popular());
    }
    final start = random.nextInt(4600);
    for (var i = 0; i < 400; i++) {
      result.add(start + i);
    }
  }
  return result.sublist(0, reads);
}

/// Other products become popular after every 3,000 reads.
List<int> _changing(int reads, int seed) {
  final random = Random(seed);
  final reader = _Reader(random, products: 5000);
  var names = [for (var i = 0; i < 5000; i++) i];
  return [
    for (var i = 0; i < reads; i++)
      () {
        if (i % 3000 == 2999) names = [...names]..shuffle(random);
        return names[reader.popular()];
      }(),
  ];
}

Future<void> _eviction(Report report, int reads) async {
  const runs = 5;
  for (final (name, workload, mustImprove) in [
    ('popular products', _popular, false),
    ('popular products and scrolling', _scrolling, true),
    ('popularity that changes', _changing, false),
  ]) {
    final shares = <EvictionPolicy, List<double>>{};
    var most = 0;
    for (final policy in EvictionPolicy.values) {
      for (var run = 0; run < runs; run++) {
        final client = DataClient(
          config: ClientConfig(maxInactiveQueries: 256, eviction: policy),
        );
        var loads = 0;
        final order = workload(reads, run);
        for (final product in order) {
          await client.fetch(
            DataQuery<int>(
              key: QueryKey([product]),
              fetcher: (_) {
                loads++;
                return product;
              },
              policy: const QueryPolicy(staleTime: Duration(hours: 1)),
            ),
          );
          most = max(most, client.stats.queries);
        }
        (shares[policy] ??= []).add(1 - loads / reads);
        await client.close();
      }
    }
    double middle(EvictionPolicy policy) =>
        (shares[policy]!..sort())[runs ~/ 2];
    String percent(double share) => '${(share * 100).toStringAsFixed(1)}%';
    final recent = middle(EvictionPolicy.leastRecent);
    final used = middle(EvictionPolicy.leastUsed);
    report
      ..add(
        '$name, from memory',
        '${percent(recent)} leastRecent, ${percent(used)} leastUsed',
      )
      ..check('  no more than 256 unused queries', most <= 257);
    if (mustImprove) {
      report.check('  leastUsed saves requests', used > recent + 0.01);
    }
  }
}

/// Refuses requests above [perSecond], and says when to come back.
final class _BusyServer {
  _BusyServer(this.clock, this.perSecond);

  final Clock clock;
  final int perSecond;
  int sent = 0;
  int refused = 0;
  int _second = -1;
  int _served = 0;

  Future<int> load() async {
    sent++;
    final second = clock.elapsed().inSeconds;
    if (second != _second) {
      _second = second;
      _served = 0;
    }
    final isRefused = ++_served > perSecond;
    final answer = Completer<void>();
    clock.schedule(const Duration(milliseconds: 80), answer.complete);
    await answer.future;
    if (!isRefused) return 1;
    refused++;
    throw const TransportFailure(
      TransportProblem.rateLimited,
      statusCode: 429,
      retryAfter: Duration(seconds: 1),
    );
  }
}

Future<void> _server(Report report, int requests) async {
  for (final (name, perSecond, isBusy) in [
    ('a server that allows 10 a second', 10, true),
    ('a server without a limit', 1 << 30, false),
  ]) {
    final results = <bool, ({int refused, int failed, Duration time})>{};
    for (final adapts in [false, true]) {
      final clock = FakeClock();
      final server = _BusyServer(clock, perSecond);
      final client = DataClient(
        config: ClientConfig(
          clock: clock,
          random: Random(1),
          adaptsToServer: adapts,
          maxWaiting: requests,
          defaultPolicy: const QueryPolicy(timeout: Duration(minutes: 30)),
        ),
      );
      var done = 0;
      var failed = 0;
      for (var i = 0; i < requests; i++) {
        unawaited(
          client
              .fetch(
                DataQuery<int>(
                  key: QueryKey([i]),
                  group: 'shop',
                  fetcher: (_) => server.load(),
                ),
              )
              .then((_) => done++, onError: (_) => failed++),
        );
      }
      while (done + failed < requests) {
        await Future<void>.delayed(Duration.zero);
        clock.advance(const Duration(milliseconds: 10));
      }
      results[adapts] = (
        refused: server.refused,
        failed: failed,
        time: clock.elapsed(),
      );
      await client.close();
    }
    String text(({int refused, int failed, Duration time}) result) =>
        '${result.refused} refused, ${result.failed} failed, '
        '${(result.time.inMilliseconds / 1000).toStringAsFixed(1)} s';
    final fixed = results[false]!;
    final adapted = results[true]!;
    report
      ..add('$name, fixed limit', text(fixed))
      ..add('$name, adaptsToServer', text(adapted));
    if (isBusy) {
      report
        ..check('  fewer requests are refused', adapted.refused < fixed.refused)
        ..check('  no more reads fail', adapted.failed <= fixed.failed);
    } else {
      report.check('  it is not slower', adapted.time <= fixed.time);
    }
  }
}
