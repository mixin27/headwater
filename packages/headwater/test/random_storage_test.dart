import 'dart:async';
import 'dart:math';

import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _policy = QueryPolicy(
  staleTime: Duration(seconds: 10),
  maxAge: Duration(minutes: 10),
  retentionTime: Duration(seconds: 5),
  retry: RetryPolicy.none(),
);

/// A store whose calls finish in a random number of steps.
final class _SlowStore implements CacheStore {
  _SlowStore(this.random);

  final Random random;
  final MemoryCacheStore inner = MemoryCacheStore();

  Future<R> _later<R>(Future<R> Function() call) async {
    for (var i = random.nextInt(120); i > 0; i--) {
      await null;
    }
    return call();
  }

  @override
  Future<StoredValue?> read(DataScope scope, QueryKey key) =>
      _later(() => inner.read(scope, key));
  @override
  Future<void> write(DataScope scope, QueryKey key, StoredValue value) =>
      _later(() => inner.write(scope, key, value));
  @override
  Future<void> invalidate(DataScope scope, StoreSelection selection) =>
      _later(() => inner.invalidate(scope, selection));
  @override
  Future<void> remove(DataScope scope, StoreSelection selection) =>
      _later(() => inner.remove(scope, selection));
  @override
  Future<void> clear(DataScope scope) => _later(() => inner.clear(scope));
  @override
  Future<void> prune(DateTime now) => _later(() => inner.prune(now));
}

/// Values are `user/key/number`, with numbers that only go up. Checks that no
/// read ever returns another user's value, an older value than one seen
/// before, or a value from before it was removed.
Future<String?> _run(int seed) async {
  final random = Random(seed);
  final clock = FakeClock();
  final store = _SlowStore(random);
  final log = <String>[];
  final problems = <String>[];
  var scope = alice;
  var number = 0;

  /// The lowest number that may still be seen, by user and key.
  final lowest = <String, int>{};
  final open = <void Function()>[];

  DataClient connect() => DataClient(
    scope: scope,
    config: ClientConfig(clock: clock, store: store, defaultPolicy: _policy),
  );
  var client = connect();

  DataQuery<String> item(String key) => DataQuery(
    key: QueryKey([key]),
    tags: {key},
    codec: JsonValueCodec(
      schema: 's',
      toJson: (text) => text,
      fromJson: (json) => json! as String,
    ),
    fetcher: (context) {
      final reply = Completer<String>();
      final user = context.scope.principal;
      open.add(() => reply.complete('$user/$key/${++number}'));
      return reply.future;
    },
  );

  void check(String value, String user, String key, {required bool newest}) {
    final parts = value.split('/');
    final seen = int.parse(parts[2]);
    if (parts[0] != user || parts[1] != key) {
      problems.add('$user/$key got $value');
    }
    final limit = lowest['$user/$key'] ?? 0;
    if (seen < limit) problems.add('$user/$key got $value, lowest is $limit');
    if (newest) lowest['$user/$key'] = max(limit, seen);
  }

  for (var step = 0; step < 100 && problems.isEmpty; step++) {
    final key = random.nextBool() ? 'x' : 'y';
    final user = scope.principal;
    switch (random.nextInt(11)) {
      case 0 || 1 || 2:
        log.add('read $key');
        client
            .fetch(item(key))
            .then<void>(
              (value) => check(value, user, key, newest: false),
              onError: (_) {},
            )
            .ignore();
      case 3 || 4 when open.isNotEmpty:
        log.add('finish');
        open.removeAt(random.nextInt(open.length))();
      case 5:
        final seconds = random.nextInt(12);
        log.add('advance $seconds');
        clock.advance(Duration(seconds: seconds));
      case 6:
        log.add('evict $key');
        client.evict(item(key).key);
        lowest['$user/$key'] = number + 1;
      case 7:
        log.add('invalidate $key');
        client.invalidateTags({key});
      case 8 when random.nextBool():
        final purge = random.nextBool();
        log.add('change user, purge $purge');
        final next = scope == alice ? bob : alice;
        if (purge) {
          for (final k in ['x', 'y']) {
            lowest['$user/$k'] = number + 1;
          }
        }
        final changed = client.changeScope(next, purge: purge);
        scope = next;
        // Fails if the clock moves on before the disk is done.
        changed.ignore();
      case 9 when random.nextInt(3) == 0:
        log.add('restart');
        await client.close();
        client = connect();
      default:
        continue;
    }
    // Delivers finished reads, while most disk calls are still running.
    await settle();
    for (final k in ['x', 'y']) {
      final value = client.peek(item(k)).valueOrNull;
      if (value != null) check(value, scope.principal, k, newest: true);
    }
  }
  await client.close();
  await settle();
  if (clock.activeTimers != 0) problems.add('timers left');
  if (problems.isEmpty) return null;
  return 'seed $seed: ${problems.join('; ')}\n${log.join('\n')}';
}

void main() {
  // A failure prints its seed and every step before it.
  test('no user, removal or restart brings back the wrong value', () async {
    for (var seed = 0; seed < 300; seed++) {
      final problem = await _run(seed);
      if (problem != null) fail(problem);
    }
  });
}
