import 'package:test/test.dart';

import 'support/harness.dart';

/// Undoes every write once and runs it again, like a database that another
/// connection read at the commit.
final class _BusyStore implements DurableSyncStore {
  final MemorySyncStore _store = MemorySyncStore();

  @override
  Future<R> read<R>(Future<R> Function(SyncReader reader) action) =>
      _store.read(action);

  @override
  Future<R> write<R>(Future<R> Function(SyncWriter writer) action) async {
    const undone = FormatException('undone');
    try {
      await _store.write((writer) async {
        await action(writer);
        throw undone;
      });
    } on FormatException catch (error) {
      if (!identical(error, undone)) rethrow;
    }
    return _store.write(action);
  }
}

void main() {
  late ShopServer server;
  setUp(() => server = ShopServer()..put(const Product('a', stock: 10)));

  test('a sale made offline survives a restart and arrives once', () async {
    final device = Device(server);
    await settleAll();
    server.beforeSend = () => throw ShopServer.offline;
    final entry = await device.sync.add(sell, const Sale('s1', 'a', 2));
    expect(entry.status, OutboxStatus.waiting);
    expect(await device.stock('a'), 8, reason: 'visible at once');
    await settleAll();
    await device.crash(downtime: const Duration(days: 3));
    expect(await device.stock('a'), 8);
    expect(server.applied, isEmpty);

    server.beforeSend = null;
    device.client.revalidate();
    await device.advance(const Duration(minutes: 5));
    expect(server.applied, [entry.id]);
    expect(server.product('a')!.stock, 8);
    expect(await device.stock('a'), 8);
    expect((await device.sync.entry(entry.id))!.status, OutboxStatus.confirmed);
    expect((await device.sync.status()).isDone, isTrue);
  });

  test('shows that a record waits for the server', () async {
    final device = Device(server);
    await settleAll();
    final seen = <(int, bool)>[];
    device.sync
        .watch(products, 'a')
        .listen(
          (record) => seen.add((record!.value.stock, record.isPending)),
          onError: (_) {},
        );
    server.beforeSend = () => throw ShopServer.offline;
    await device.sync.add(sell, const Sale('s1', 'a'));
    await settleAll();
    server.beforeSend = null;
    await device.sync.syncNow();
    await settleAll();
    expect(seen.first, (10, false));
    expect(seen, contains((9, true)));
    expect(seen.last, (9, false));
  });

  test('a write that cannot be saved fails and shows nothing', () async {
    final device = Device(server);
    await settleAll();
    device.store.commitFailure = const FormatException('disk full');
    await expectLater(
      device.sync.add(sell, const Sale('s1', 'a')),
      throwsA(isA<StorageFailure>()),
    );
    device.store.commitFailure = null;
    expect(await device.stock('a'), 10);
    expect(await device.sync.outbox(), isEmpty);
    await device.sync.add(sell, const Sale('s1', 'a'));
    expect(await device.stock('a'), 9);
  });

  test('a write that the store runs again counts once', () async {
    server.put(const Product('a', stock: 10));
    final observer = RecordingObserver();
    final client = DataClient(
      scope: alice,
      config: ClientConfig(clock: FakeClock(), observers: [observer]),
    );
    final sync = SyncEngine(
      client,
      store: _BusyStore(),
      backend: server.backend(),
      collections: [products, sales],
      operations: [sell],
      feeds: everything,
      policy: const SyncPolicy(pullInterval: null),
    );
    addTearDown(() async {
      await sync.close();
      await client.close();
    });
    await settleAll();
    final entry = await sync.add(sell, const Sale('s', 'a'));
    await settleAll();
    expect(server.applied, [entry.id]);
    expect((await sync.read(products, 'a'))!.value.stock, 9);
    expect([for (final entry in await sync.outbox()) entry.id], [entry.id]);
    expect(
      observer.events.where((e) => e.kind == DataEventKind.syncQueued),
      hasLength(1),
    );
  });

  test('an error of the app is passed on, and nothing is saved', () async {
    final device = Device(server);
    await settleAll();
    await expectLater(
      device.sync.edit(
        productEdits,
        'a',
        (product) => throw const FormatException('no'),
      ),
      throwsFormatException,
    );
    await expectLater(
      device.sync.add(
        SyncOperation<int>(
          name: 'sell',
          toJson: (n) => n,
          fromJson: (_) => 0,
          changes: (_) => const [],
        ),
        1,
      ),
      throwsA(isA<ConfigurationFailure>()),
    );
    expect(await device.sync.outbox(), isEmpty);
  });

  test('adding the same write twice does nothing', () async {
    final device = Device(server);
    await settleAll();
    await Future.wait([
      device.sync.add(sell, const Sale('s1', 'a', 2), id: 's1'),
      device.sync.add(sell, const Sale('s1', 'a', 2), id: 's1'),
    ]);
    await settleAll();
    await device.sync.add(sell, const Sale('s1', 'a', 2), id: 's1');
    await settleAll();
    expect(server.product('a')!.stock, 8);
    expect(server.received, ['s1']);
    await expectLater(
      device.sync.add(sell, const Sale('s1', 'a', 3), id: 's1'),
      throwsA(isA<ConfigurationFailure>()),
    );
  });

  test('refuses more writes than allowed', () async {
    server.beforeSend = () => throw ShopServer.offline;
    final device = Device(
      server,
      policy: const SyncPolicy(maxWaiting: 2, pullInterval: null),
    );
    await device.sync.add(sell, const Sale('s1', 'a'));
    await device.sync.add(sell, const Sale('s2', 'a'));
    await expectLater(
      device.sync.add(sell, const Sale('s3', 'a')),
      throwsA(isA<CapacityFailure>()),
    );
    server.beforeSend = null;
    await device.sync.syncNow();
    await device.sync.add(sell, const Sale('s3', 'a'));
  });

  test('a refused write is taken back, and later ones stay', () async {
    final device = Device(server);
    await settleAll();
    server.beforeSend = () => throw ShopServer.offline;
    final a = await device.sync.add(sell, const Sale('s1', 'a', 11));
    final b = await device.sync.add(sell, const Sale('s2', 'a', 3));
    expect(await device.stock('a'), -4);
    server.beforeSend = null;
    await device.sync.syncNow();
    expect(await device.statuses(), {
      a.id: OutboxStatus.rejected,
      b.id: OutboxStatus.confirmed,
    });
    expect((await device.sync.entry(a.id))!.failureCode, 'sold_out');
    expect(await device.stock('a'), 7);
    expect(await device.sync.read(sales, 's1'), isNull);
    expect(await device.sync.read(sales, 's2'), isNotNull);
    final status = await device.sync.status();
    expect(status.needsAttention, 1);
    expect(status.isDone, isFalse);

    // After more stock arrived, the refused sale can be sent as a new one.
    server.put(const Product('a', stock: 50));
    final again = await device.sync.retry(a.id);
    expect(again.id, isNot(a.id));
    await settleAll();
    expect(server.product('a')!.stock, 39);
    expect((await device.sync.entry(a.id))!.replacedBy, again.id);
  });

  test('an unsent write can be given up, a sent one cannot', () async {
    final device = Device(server);
    await settleAll();
    server.beforeSend = () => throw ShopServer.offline;
    final a = await device.sync.add(sell, const Sale('s1', 'a'));
    await settleAll();
    expect(await device.sync.discard(a.id), isTrue);
    expect(await device.stock('a'), 10);
    server
      ..beforeSend = null
      ..afterSend = () => throw ShopServer.interrupted;
    final b = await device.sync.add(sell, const Sale('s2', 'a'));
    await device.sync.syncNow();
    expect(await device.sync.discard(b.id), isFalse, reason: 'it may be sold');
    server.afterSend = null;
    await device.sync.syncNow();
    expect(server.applied, [b.id]);
    expect(await device.sync.discard(b.id), isFalse);
  });

  group('order', () {
    test('edits of one record go in order', () async {
      server.put(const Product('b', stock: 5));
      final device = Device(server);
      await settleAll();
      final held = <String>{};
      device.backend = SyncBackend(
        send: (entry, _) async {
          if (held.contains(entry.id)) throw ShopServer.interrupted;
          return server.handle(entry);
        },
        pull: server.pull,
        remembersFor: const Duration(days: 1),
      );
      await device.crash();
      held.add('1');
      await device.sync.addGroupOf(mergedEdits, 'a', 1, id: '1');
      await device.sync.addGroupOf(mergedEdits, 'a', 2, id: '2');
      await device.sync.add(sell, const Sale('s', 'b'), id: '3');
      await device.sync.add(sell, const Sale('t', 'a'), id: '4');
      await settleAll();
      await device.advance(const Duration(milliseconds: 100));
      expect(server.applied, isNot(contains('2')));
      held.clear();
      await device.sync.syncNow();
      await device.advance(const Duration(minutes: 1));
      expect((await device.sync.status()).isDone, isTrue);
      final prices = <int>[];
      for (final record in server.log) {
        if (record.ref != products.ref('a')) continue;
        final price = record.data!['price']! as int;
        if (prices.isEmpty || prices.last != price) prices.add(price);
      }
      expect(prices, [0, 1, 2]);
      expect(server.product('a')!.stock, 9);
    });

    test('a sale waits until the server has the product', () async {
      final device = Device(server);
      await settleAll();
      var isDown = true;
      device.backend = SyncBackend(
        send: (entry, _) async {
          if (isDown && entry.operations.single.name != 'sell') {
            throw ShopServer.interrupted;
          }
          return server.handle(entry);
        },
        pull: server.pull,
        remembersFor: const Duration(days: 1),
      );
      await device.crash();
      final create = await device.sync.addGroup([
        productEdits.create(const Product('new', stock: 5)),
      ]);
      final sale = await device.sync.add(sell, const Sale('s1', 'new'));
      await device.sync.syncNow();
      expect(server.received, isEmpty);
      isDown = false;
      await device.advance(const Duration(minutes: 1));
      expect(server.applied, [create.id, sale.id]);
    });

    test('a write waits for the one it needs', () async {
      final device = Device(server);
      await settleAll();
      server.beforeSend = () => throw ShopServer.offline;
      final sale = await device.sync.add(sell, const Sale('s1', 'a'));
      final payment = await device.sync.add(
        pay,
        {'amount': 5},
        after: {sale.id},
      );
      server.beforeSend = null;
      await device.sync.syncNow();
      expect(server.applied, [sale.id, payment.id]);
      // One that is done can still be named.
      final late = await device.sync.add(pay, {'amount': 6}, after: {sale.id});
      await settleAll();
      expect(server.applied.last, late.id);
    });

    test('a refusal also refuses what needs it, and so does a retry', () async {
      final device = Device(server);
      await settleAll();
      server.beforeSend = () => throw ShopServer.offline;
      final sale = await device.sync.add(sell, const Sale('s1', 'a', 11));
      final payment = await device.sync.add(
        pay,
        {'amount': 5},
        after: {sale.id},
      );
      final receipt = await device.sync.add(
        pay,
        {'amount': 1},
        after: {payment.id},
      );
      server.beforeSend = null;
      await device.sync.syncNow();
      expect((await device.statuses()).values.toSet(), {OutboxStatus.rejected});
      final failed = (await device.sync.entry(receipt.id))!;
      expect(failed.failureCode, SyncEngine.missingWrite);
      expect(server.received, [sale.id]);
      await expectLater(
        device.sync.add(pay, {'amount': 1}, after: {sale.id}),
        throwsA(isA<ConfigurationFailure>()),
      );

      server.put(const Product('a', stock: 20));
      await device.sync.retry(sale.id);
      await settleAll();
      expect(server.applied, hasLength(3));
      expect((await device.sync.status()).isDone, isTrue);
    });

    test('giving up a write refuses what needs it', () async {
      server.beforeSend = () => throw ShopServer.offline;
      final device = Device(server);
      final sale = await device.sync.add(sell, const Sale('s1', 'a'));
      final payment = await device.sync.add(
        pay,
        {'amount': 5},
        after: {sale.id},
      );
      await device.sync.discard(sale.id);
      expect(
        (await device.sync.entry(payment.id))!.status,
        OutboxStatus.rejected,
      );
    });

    test('a write cannot wait for an unknown one', () async {
      final device = Device(server);
      await expectLater(
        device.sync.add(pay, {'amount': 1}, after: {'nothing'}),
        throwsA(isA<ConfigurationFailure>()),
      );
    });
  });

  group('groups', () {
    test('are accepted or refused as a whole', () async {
      final device = Device(server);
      await settleAll();
      final bad = await device.sync.addGroup([
        sell(const Sale('s1', 'a', 2)),
        pay({'amount': 0}),
      ]);
      expect(await device.stock('a'), 8);
      await settleAll();
      expect((await device.sync.entry(bad.id))!.failureCode, 'no_money');
      expect(server.product('a')!.stock, 10);
      expect(await device.stock('a'), 10);
      final good = await device.sync.addGroup([
        sell(const Sale('s1', 'a', 2)),
        pay({'amount': 7}),
      ]);
      await settleAll();
      expect(server.applied, [good.id]);
      expect(await device.stock('a'), 8);
    });

    test('are never split for a server that cannot take them', () async {
      final device = Device(server, backend: server.backend(groups: false));
      await expectLater(
        device.sync.addGroup([
          sell(const Sale('s1', 'a')),
          pay({'amount': 7}),
        ]),
        throwsA(isA<ConfigurationFailure>()),
      );
      expect(await device.sync.outbox(), isEmpty);
      await device.sync.addGroup([sell(const Sale('s1', 'a'))]);
    });
  });

  test('sends many writes in few requests', () async {
    server.put(const Product('a', stock: 1000));
    var requests = 0;
    server.beforeSend = () => throw ShopServer.offline;
    final device = Device(server, backend: server.backend(maxBatch: 50));
    for (var i = 0; i < 120; i++) {
      await device.sync.add(sell, Sale('s$i', 'a'));
    }
    server.beforeSend = () => requests++;
    await device.sync.syncNow();
    expect(server.applied, hasLength(120));
    expect(server.applied.toSet(), hasLength(120));
    expect(requests, 3);
    expect(await device.stock('a'), 880);
  });

  test('a write of an unknown operation is kept for later', () async {
    server.beforeSend = () => throw ShopServer.offline;
    final device = Device(server);
    await settleAll();
    final entry = await device.sync.add(sell, const Sale('s1', 'a'));
    await device.sync.close();
    // An app version without this operation.
    final other = SyncEngine(
      device.client,
      store: device.store,
      backend: device.backend,
      collections: [products, sales],
      operations: const [],
      policy: const SyncPolicy(pullInterval: null),
    );
    server.beforeSend = null;
    await other.syncNow();
    expect(server.received, isEmpty);
    final kept = (await other.entry(entry.id))!;
    expect(kept.status, OutboxStatus.waiting);
    expect(kept.failureCode, 'unknown_operation');
    await other.close();
    await device.crash(downtime: const Duration(minutes: 5));
    expect(server.applied, [entry.id]);
  });

  test('an older format of a write is upgraded', () async {
    server.beforeSend = () => throw ShopServer.offline;
    final device = Device(server);
    await settleAll();
    final entry = await device.sync.add(sell, const Sale('s1', 'a', 3));
    await device.sync.close();
    final newSell = SyncOperation<(String, String, int)>(
      name: 'sell',
      version: 2,
      toJson: (sale) => {'id': sale.$1, 'item': sale.$2, 'pieces': sale.$3},
      fromJson: (json) => (
        json['id']! as String,
        json['item']! as String,
        json['pieces']! as int,
      ),
      upgrade: (json, from) => {
        'id': json['id'],
        'item': json['product'],
        'pieces': json['count'],
      },
      changes: (sale) => [
        products.patch(sale.$2, (p) => p.copyWith(stock: p.stock - sale.$3)),
      ],
    );
    server.beforeSend = null;
    final other = SyncEngine(
      device.client,
      store: device.store,
      backend: device.backend,
      collections: [products, sales],
      operations: [newSell],
      feeds: everything,
    );
    expect((await other.read(products, 'a'))!.value.stock, 7);
    await other.syncNow();
    expect(server.applied, [entry.id]);
    await other.close();
  });

  test('finished writes are forgotten after a while', () async {
    final device = Device(server);
    await device.sync.add(sell, const Sale('s1', 'a'));
    final refused = await device.sync.add(sell, const Sale('s2', 'a', 99));
    await settleAll();
    expect(await device.sync.outbox(), hasLength(2));
    await device.crash(downtime: const Duration(days: 8));
    expect((await device.statuses()).keys, [refused.id]);
  });

  test('tells queries that their data is out of date', () async {
    final device = Device(server);
    await settleAll();
    var loads = 0;
    final report = DataQuery<int>(
      key: QueryKey(const ['report']),
      tags: const {'reports'},
      fetcher: (_) => ++loads,
    );
    device.client.watch(report).listen(null);
    await settleAll();
    final tagged = SyncOperation<Json>(
      name: 'pay',
      toJson: (json) => json,
      fromJson: (json) => json,
      changes: (_) => const [],
      invalidatesTags: const {'reports'},
    );
    await device.sync.close();
    final other = SyncEngine(
      device.client,
      store: device.store,
      backend: device.backend,
      collections: [products],
      operations: [tagged],
    );
    await other.add(tagged, {'amount': 1});
    await settleAll();
    expect(loads, 2);
    await other.close();
  });

  test('says how it was set up wrongly', () {
    final client = DataClient();
    addTearDown(client.close);
    void expectRefused({
      List<SyncCollection<Object?>>? collections,
      List<SyncOperation<Object?>> operations = const [],
      List<SyncFeed> feeds = const [],
      SyncBackend? backend,
      SyncPolicy policy = const SyncPolicy(),
    }) => expect(
      () => SyncEngine(
        client,
        store: MemorySyncStore(),
        backend: backend ?? server.backend(),
        collections: collections ?? [products],
        operations: operations,
        feeds: feeds,
        policy: policy,
      ),
      throwsA(isA<ConfigurationFailure>()),
    );
    expectRefused(collections: [products, products]);
    expectRefused(operations: [sell, sell]);
    expectRefused(
      feeds: const [
        SyncFeed('f', collections: {'nothing'}),
      ],
    );
    expectRefused(
      feeds: const [
        SyncFeed('f', collections: {'products'}),
        SyncFeed('g', collections: {'products'}),
      ],
    );
    expectRefused(
      feeds: const [
        SyncFeed('f', collections: {'products'}),
      ],
      backend: SyncBackend(send: (_, _) async => const SendAccepted()),
    );
    expectRefused(
      operations: [
        SyncOperation<int>(
          name: 'x',
          toJson: (n) => n,
          fromJson: (_) => 0,
          changes: (_) => const [],
          onConflict: OnConflict.mergeFields,
        ),
      ],
    );
    expectRefused(policy: const SyncPolicy(maxRequests: 0));
    expectRefused(policy: const SyncPolicy(sendTimeout: Duration.zero));
  });
}

extension on SyncEngine {
  /// Sets the price of a product, with a chosen ID.
  Future<OutboxEntry> addGroupOf(
    RecordEdits<Product> edits,
    String product,
    int price, {
    required String id,
  }) async {
    final before = (await read(products, product))!.value;
    return addGroup([
      edits.change(before, before.copyWith(price: price)),
    ], id: id);
  }
}
