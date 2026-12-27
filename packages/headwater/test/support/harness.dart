import 'dart:math';

import 'package:headwater/headwater.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

export 'package:headwater_testing/headwater_testing.dart';

const alice = DataScope(tenant: 't', principal: 'alice');
const bob = DataScope(tenant: 't', principal: 'bob');

const offline = TransportFailure(TransportProblem.offline);
const unavailable = TransportFailure(TransportProblem.server, statusCode: 503);
const signedOut = AccessFailure(AccessProblem.unauthenticated);

/// A client on a fake clock that must end with nothing left running.
class Harness {
  Harness({
    int maxInactive = 256,
    EvictionPolicy eviction = EvictionPolicy.leastRecent,
    bool adapts = false,
    int maxReads = 6,
    int maxBackground = 2,
    int maxMutations = 4,
    int maxWaiting = 256,
    QueryPolicy policy = const QueryPolicy(),
    Future<bool> Function(DataScope scope)? onUnauthenticated,
    CacheStore? store,
    DataScope scope = alice,
    FakeClock? clock,
  }) : clock = clock ?? FakeClock() {
    client = DataClient(
      scope: scope,
      config: ClientConfig(
        clock: this.clock,
        store: store,
        defaultPolicy: policy,
        maxInactiveQueries: maxInactive,
        eviction: eviction,
        adaptsToServer: adapts,
        maxConcurrentReads: maxReads,
        maxBackgroundReads: maxBackground,
        maxConcurrentMutations: maxMutations,
        maxWaiting: maxWaiting,
        onUnauthenticated: onUnauthenticated,
        observers: [observer],
        random: Random(1),
      ),
    );
    addTearDown(() async {
      await client.close();
      await settle();
      expect(client.stats.toString(), empty);
      expect(this.clock.activeTimers, 0, reason: 'timers left after close');
    });
  }

  static const empty =
      'ClientStats(queries: 0, requests: 0, watchers: 0, reads: 0, '
      'mutations: 0)';

  final FakeClock clock;
  final RecordingObserver observer = RecordingObserver();
  late final DataClient client;

  /// Queued work runs before time passes, as in a real event loop.
  Future<void> advance(Duration duration) async {
    await settle();
    clock.advance(duration);
    await settle();
  }

  /// Loads [query] from [source], replacing any cached value.
  Future<void> load<T>(FakeSource<T> source, DataQuery<T> query, T value) =>
      loadWith(source, query, Fetched(value));

  Future<void> loadWith<T>(
    FakeSource<T> source,
    DataQuery<T> query,
    FetchResult<T> result,
  ) async {
    final read = client.refresh(query);
    await settle();
    await source.finish(source.calls.length - 1, result);
    await read;
  }
}

DataQuery<T> query<T>(
  FakeSource<T> source, {
  List<Object?> key = const ['item'],
  QueryPolicy? policy,
  Set<String>? tags,
  String? group,
  ValueCodec<T>? codec,
  RecordOwner<T>? owner,
}) => DataQuery<T>.withInfo(
  key: QueryKey(key),
  fetcher: source.fetchWithInfo,
  policy: policy,
  tags: tags,
  codec: codec,
  owner: owner,
  group: group,
  label: 'item',
);
