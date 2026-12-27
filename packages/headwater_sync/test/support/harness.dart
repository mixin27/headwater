import 'package:headwater/headwater.dart';
import 'package:headwater_sync/headwater_sync.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

import 'shop.dart';

export 'package:headwater/headwater.dart';
export 'package:headwater_sync/headwater_sync.dart';
export 'package:headwater_testing/headwater_testing.dart';

export 'shop.dart';

const alice = DataScope(tenant: 't', principal: 'alice');
const bob = DataScope(tenant: 't', principal: 'bob');

/// Lets the engine finish everything that needs no time.
///
/// The store and the requests take many steps, so wait until nothing changes.
Future<void> settleAll() async {
  for (var i = 0; i < 60; i++) {
    await settle();
  }
}

/// One device with its database.
final class Device {
  Device(
    this.server, {
    SyncBackend? backend,
    MemorySyncStore? store,
    FakeClock? clock,
    this.feeds = everything,
    this.policy = const SyncPolicy(pullInterval: null),
    this.onUnauthenticated,
    DataScope scope = alice,
  }) : backend = backend ?? server.backend(),
       store = store ?? MemorySyncStore(),
       clock = clock ?? FakeClock() {
    start(scope);
    addTearDown(() async {
      await sync.close();
      await client.close();
    });
  }

  final ShopServer server;
  SyncBackend backend;
  final MemorySyncStore store;
  final FakeClock clock;
  final List<SyncFeed> feeds;
  final SyncPolicy policy;
  final Future<bool> Function(DataScope scope)? onUnauthenticated;
  final RecordingObserver observer = RecordingObserver();
  late DataClient client;
  late SyncEngine sync;

  void start([DataScope scope = alice]) {
    client = DataClient(
      scope: scope,
      config: ClientConfig(
        clock: clock,
        observers: [observer],
        onUnauthenticated: onUnauthenticated,
      ),
    );
    sync = SyncEngine(
      client,
      store: store,
      backend: backend,
      collections: [products, sales],
      operations: [
        sell,
        pay,
        for (final edits in [
          productEdits,
          mergedEdits,
          forcedEdits,
          modestEdits,
        ])
          edits.operation,
      ],
      feeds: feeds,
      policy: policy,
    );
  }

  /// Leaves the old engine without a chance to save anything, and starts again.
  Future<void> crash({Duration downtime = Duration.zero}) async {
    final scope = client.scope;
    store
      ..failure = const FormatException('The process is gone')
      ..commitFailure = store.failure;
    await client.close();
    await settleAll();
    store
      ..failure = null
      ..commitFailure = null;
    clock.advance(downtime);
    start(scope);
    await settleAll();
  }

  Future<void> advance(Duration time) async {
    clock.advance(time);
    await settleAll();
  }

  Future<int?> stock(String id) async =>
      (await sync.read(products, id))?.value.stock;

  Future<Map<String, OutboxStatus>> statuses() async => {
    for (final entry in await sync.outbox()) entry.id: entry.status,
  };
}
