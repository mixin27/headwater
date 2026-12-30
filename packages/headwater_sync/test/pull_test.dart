import 'dart:async';

import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late ShopServer server;
  setUp(() => server = ShopServer());

  Future<List<String>> ids(Device device) async => [
    for (final record in await device.sync.readAll(products)) record.id,
  ];

  void fill(int count) {
    for (var i = 0; i < count; i++) {
      server.put(Product('p${'$i'.padLeft(3, '0')}', stock: i));
    }
  }

  test('reads pages up to the end, then only changes', () async {
    fill(25);
    server.pageSize = 10;
    final device = Device(server);
    await settleAll();
    expect(await ids(device), hasLength(25));
    expect(server.pulls, 3);
    server
      ..put(const Product('p001', stock: 77))
      ..remove('p002');
    final status = await device.sync.syncNow();
    expect(server.pulls, 4);
    expect(await device.stock('p001'), 77);
    expect(await ids(device), hasLength(24));
    expect(status.pulledAt, device.clock.nowUtc());
  });

  test('goes on after a crash where the last page was saved', () async {
    fill(50);
    server.pageSize = 10;
    var pages = 0;
    server.beforePull = () {
      if (++pages == 3) throw ShopServer.interrupted;
    };
    final device = Device(server);
    await settleAll();
    expect(await ids(device), hasLength(20));
    // The records and the cursor are saved together, so neither is ahead.
    pages = 10;
    final before = server.pulls;
    await device.crash();
    expect(server.pulls - before, 3);
    expect(await ids(device), hasLength(50));
  });

  test('a page that cannot be saved is read again', () async {
    fill(5);
    final device = Device(server);
    device.store.commitFailure = const FormatException('disk full');
    await settleAll();
    device.store.commitFailure = null;
    expect(await ids(device), isEmpty);
    await device.advance(const Duration(minutes: 1));
    expect(await ids(device), hasLength(5));
  });

  test('a record that cannot be read stops the page', () async {
    fill(1);
    server.log.add(
      RemoteRecord(products.ref('bad'), const {'id': 'bad'}, revision: 1),
    );
    final device = Device(server);
    await settleAll();
    expect((await device.sync.status()).failure, isA<DataFormatFailure>());
    expect(await ids(device), isEmpty);
  });

  test('collections that the app does not know are skipped', () async {
    fill(1);
    server.log.add(
      const RemoteRecord(RecordRef('news', '1'), {'x': 1}, revision: 1),
    );
    final device = Device(server);
    await settleAll();
    expect((await device.sync.status()).failure, isNull);
    expect(await ids(device), hasLength(1));
  });

  test('reads again after the interval and when something changed', () async {
    final device = Device(
      server,
      policy: const SyncPolicy(pullInterval: Duration(minutes: 5)),
    );
    await settleAll();
    expect(server.pulls, 1);
    await device.advance(const Duration(minutes: 4));
    expect(server.pulls, 1);
    await device.advance(const Duration(minutes: 1));
    expect(server.pulls, 2);
    device.client.revalidate();
    await device.advance(const Duration(seconds: 5));
    expect(server.pulls, 3);
  });

  test('a feed that does not advance is an error, not a loop', () async {
    final device = Device(
      server,
      backend: SyncBackend(
        send: (_, _) async => const SendAccepted(),
        pull: (_, _, _) async {
          server.pulls++;
          return const PullPage([], cursor: 'same', hasMore: true);
        },
      ),
    );
    await settleAll();
    expect(server.pulls, 2);
    expect((await device.sync.status()).failure, isA<DataFormatFailure>());
  });

  test('a long feed lets writes go in between', () async {
    fill(100);
    server.pageSize = 1;
    late final Device device;
    late final Future<OutboxEntry> added;
    var pullsBefore = 0;
    server
      ..beforePull = () {
        if (server.pulls == 5) {
          added = device.sync.add(sell, const Sale('s1', 'p050'));
        }
      }
      ..beforeSend = () => pullsBefore = server.pulls;
    device = Device(server);
    await settleAll();
    await settleAll();
    expect(server.applied, [(await added).id]);
    expect(pullsBefore, inInclusiveRange(5, 25));
    expect(await ids(device), hasLength(100));
    expect(await device.stock('p050'), 49);
  });

  group('after the cursor expired', () {
    test('everything is read again, and unsent writes stay', () async {
      fill(30);
      server.pageSize = 10;
      final device = Device(server);
      await settleAll();
      server.beforeSend = () => throw ShopServer.offline;
      final sale = await device.sync.add(sell, const Sale('s1', 'p020', 5));
      await settleAll();
      server
        ..remove('p000')
        ..put(const Product('p020', stock: 50))
        ..put(const Product('new'))
        ..oldestCursor = 1000;
      // It fails in the middle, and the app is killed.
      var pages = 0;
      server.beforePull = () {
        if (++pages == 3) throw ShopServer.interrupted;
      };
      await device.sync.syncNow();
      expect(pages, 3);
      expect(await ids(device), contains('p000'), reason: 'still the old copy');
      expect(await device.stock('p020'), 15);
      pages = 10;
      server.oldestCursor = 0;
      await device.crash();
      expect(await ids(device), hasLength(30));
      expect(await ids(device), isNot(contains('p000')));
      expect(await ids(device), contains('new'));
      expect(await device.stock('p020'), 45, reason: 'the sale is on top');
      expect((await device.sync.entry(sale.id))!.status, OutboxStatus.waiting);
      expect(device.observer.count(DataEventKind.syncRebuildStarted), 1);
      server.beforeSend = null;
      await device.sync.syncNow();
      expect(server.product('p020')!.stock, 45);
      expect(await device.stock('p020'), 45);
    });

    test('a record that was made meanwhile is not removed', () async {
      fill(30);
      server.pageSize = 10;
      final device = Device(server);
      await settleAll();
      server.oldestCursor = 1000;
      var pages = 0;
      server.beforePull = () {
        if (++pages == 3) throw ShopServer.interrupted;
      };
      await device.sync.syncNow();
      server
        ..oldestCursor = 0
        ..beforePull = () {
          throw ShopServer.offline;
        };
      await device.sync.addGroup([productEdits.create(const Product('mine'))]);
      await settleAll();
      expect(server.product('mine'), isNotNull);
      server.beforePull = null;
      // A server that lists only what was there when the copy began.
      final log = [...server.log];
      server.log.removeWhere((record) => record.ref.id == 'mine');
      await device.sync.syncNow();
      expect(await ids(device), contains('mine'));
      server.log
        ..clear()
        ..addAll(log);
      await device.sync.syncNow();
      expect(await ids(device), contains('mine'));
    });

    test('an old answer does not take the place of a newer record', () async {
      server = ShopServer(namesWrites: false);
      fill(10);
      server.pageSize = 4;
      final device = Device(server);
      await settleAll();
      server.afterSend = () => throw ShopServer.interrupted;
      await device.sync.add(sell, const Sale('s1', 'p003', 1));
      await settleAll();
      server
        ..put(server.product('p003')!.copyWith(price: 99))
        ..oldestCursor = 1000;
      // The answer comes when half of the new copy is there.
      var pages = 0;
      server.beforePull = () {
        if (++pages == 3) throw ShopServer.interrupted;
      };
      await device.sync.syncNow();
      expect(pages, 3);
      server
        ..afterSend = null
        ..oldestCursor = 0;
      await device.sync.syncNow();
      await device.sync.syncNow();
      expect((await device.sync.status()).isDone, isTrue);
      expect((await device.sync.read(products, 'p003'))!.value.price, 99);
    });

    test('a copy from a server that lags behind changes nothing', () async {
      final device = Device(server);
      var isExpired = false;
      RemoteRecord tea(int price, int revision) => RemoteRecord(
        products.ref('tea'),
        Product('tea', price: price).toJson(),
        revision: revision,
      );
      device.backend = SyncBackend(
        send: (entry, _) async => server.handle(entry),
        pull: (feed, cursor, _) async {
          if (isExpired && cursor == 'new') return const PullPage.expired();
          return isExpired
              ? PullPage([tea(1, 4)], cursor: 'old')
              : PullPage([tea(2, 5)], cursor: 'new');
        },
      );
      await device.crash();
      isExpired = true;
      await device.sync.syncNow();
      expect(device.observer.count(DataEventKind.syncRebuildStarted), 1);
      expect((await device.sync.read(products, 'tea'))!.value.price, 2);
    });

    test('a write that arrives late is noticed in the new copy', () async {
      server = ShopServer(hasReceipts: false);
      fill(10);
      server.pageSize = 4;
      final device = Device(server);
      await settleAll();
      server.beforeSend = () => throw ShopServer.interrupted;
      final entry = await device.sync.add(sell, const Sale('s1', 'p003', 1));
      await settleAll();
      expect(await device.statuses(), {entry.id: OutboxStatus.uncertain});
      server.oldestCursor = 1000;
      var pages = 0;
      server.beforePull = () {
        // The network delivers it after the new copy was begun.
        if (++pages == 3) {
          server
            ..oldestCursor = 0
            ..handle(entry);
        }
      };
      await device.sync.syncNow();
      expect(server.applied, [entry.id]);
      expect(await device.statuses(), {entry.id: OutboxStatus.confirmed});
      expect(await device.stock('p003'), 2);
    });

    test('a server that forgets at once is asked less and less', () async {
      var downloads = 0;
      final device = Device(
        server,
        backend: SyncBackend(
          send: (_, _) async => const SendAccepted(),
          pull: (_, cursor, _) async {
            if (cursor != null) return const PullPage.expired();
            if (++downloads > 200) fail('It never stops.');
            return PullPage(const [], cursor: '$downloads', hasMore: true);
          },
        ),
      );
      await settleAll();
      expect(downloads, lessThan(4));
      expect((await device.sync.status()).failure, isA<DataFormatFailure>());
      for (var i = 0; i < 360; i++) {
        await device.advance(const Duration(seconds: 10));
      }
      expect(downloads, inInclusiveRange(25, 140));
    });

    test('a server that never has a valid cursor is an error', () async {
      final device = Device(
        server,
        backend: SyncBackend(
          send: (_, _) async => const SendAccepted(),
          pull: (_, _, _) async => const PullPage.expired(),
        ),
      );
      await settleAll();
      expect((await device.sync.status()).failure, isA<DataFormatFailure>());
    });
  });

  test('a new version of a feed is read from the start', () async {
    fill(3);
    final device = Device(server);
    await settleAll();
    // The older app did not know this collection.
    await device.store.write(
      (writer) => writer.removeRecord(alice, products.ref('p001')),
    );
    await device.sync.close();
    final other = SyncEngine(
      device.client,
      store: device.store,
      backend: device.backend,
      collections: [products, sales],
      operations: [sell],
      feeds: const [
        SyncFeed('shop', collections: {'products', 'sales'}, version: 2),
      ],
    );
    await other.syncNow();
    expect(await other.readAll(products), hasLength(3));
    final pulls = server.pulls;
    await other.syncNow();
    expect(server.pulls, pulls + 1);
    await other.close();
  });

  test('a slow worker does not move the cursor back', () async {
    fill(10);
    server.pageSize = 4;
    final page = Completer<void>();
    final asked = <String?>[];
    final device = Device(
      server,
      backend: SyncBackend(
        send: (entry, _) async => server.handle(entry),
        pull: (feed, cursor, context) async {
          asked.add(cursor);
          final result = await server.pull(feed, cursor, context);
          if (asked.length == 1) await page.future;
          return result;
        },
      ),
    );
    await settleAll();
    final other = Device(server, store: device.store);
    await settleAll();
    expect(await ids(other), hasLength(10));
    page.complete();
    await settleAll();
    expect(asked, [null, '10'], reason: 'it goes on where the other one is');
  });

  group('an own change that comes back', () {
    for (final (name, namesWrites, returnsRecords) in [
      ('with its ID', true, false),
      ('without its ID', false, false),
      ('in the answer', false, true),
    ]) {
      test('$name counts once', () async {
        server = ShopServer(
          namesWrites: namesWrites,
          returnsRecords: returnsRecords,
        )..put(const Product('a', stock: 10));
        final device = Device(server);
        await settleAll();
        final seen = <int>[];
        device.sync
            .watch(products, 'a')
            .listen((record) => seen.add(record!.value.stock), onError: (_) {});
        await device.sync.add(sell, const Sale('s1', 'a', 2));
        await settleAll();
        await device.sync.add(sell, const Sale('s2', 'a', 3));
        await settleAll();
        server.put(server.product('a')!.copyWith(stock: 20));
        await device.sync.syncNow();
        await settleAll();
        expect(seen.toSet(), {10, 8, 5, 20});
        expect((await device.sync.status()).isDone, isTrue);
        expect((await device.sync.read(products, 'a'))!.isPending, isFalse);
      });
    }

    test('before its answer counts once, over a live connection', () async {
      server.put(const Product('a', stock: 10));
      final answer = Completer<void>();
      final device = Device(server);
      await settleAll();
      device.backend = SyncBackend(
        send: (entry, _) async {
          final result = server.handle(entry);
          await answer.future;
          return result;
        },
        pull: server.pull,
      );
      await device.crash();
      await device.sync.add(sell, const Sale('s1', 'a', 2));
      await settleAll();
      await device.sync.receive(server.log.skip(1).toList());
      expect(await device.stock('a'), 8);
      answer.complete();
      await settleAll();
      expect(await device.stock('a'), 8);
      // An old message changes nothing.
      await device.sync.receive([server.log.first]);
      expect(await device.stock('a'), 8);
      await expectLater(
        device.sync.receive([
          RemoteRecord(products.ref('a'), const Product('a').toJson()),
        ]),
        throwsA(isA<ConfigurationFailure>()),
      );
    });

    test('in the answer for a later one counts once', () async {
      server = ShopServer(namesWrites: false)
        ..put(const Product('a', stock: 10));
      final device = Device(server);
      await settleAll();
      server.beforePull = () => throw ShopServer.offline;
      var isFirst = true;
      device.backend = SyncBackend(
        send: (entry, _) async {
          final result = server.handle(entry);
          if (!isFirst) return result;
          isFirst = false;
          return const SendAccepted();
        },
        pull: server.pull,
      );
      await device.crash();
      await device.sync.add(sell, const Sale('s1', 'a', 2));
      await settleAll();
      expect(await device.stock('a'), 8, reason: 'still on top');
      await device.sync.add(sell, const Sale('s2', 'a', 3));
      await settleAll();
      expect(await device.stock('a'), 5);
    });

    test('settles a write whose outcome was unknown', () async {
      server = ShopServer(hasReceipts: false)
        ..put(const Product('a', stock: 10));
      final device = Device(server);
      await settleAll();
      server
        ..afterSend = (() => throw ShopServer.interrupted)
        ..beforePull = () => throw ShopServer.offline;
      final entry = await device.sync.add(sell, const Sale('s1', 'a', 2));
      await settleAll();
      expect(
        (await device.sync.entry(entry.id))!.status,
        OutboxStatus.uncertain,
      );
      server.beforePull = null;
      await device.sync.syncNow();
      expect(
        (await device.sync.entry(entry.id))!.status,
        OutboxStatus.confirmed,
      );
      expect(await device.stock('a'), 8);
      expect(server.received, hasLength(1));
    });
  });

  test('records without a feed keep what was sent', () async {
    server.put(const Product('a', stock: 10));
    final device = Device(
      server,
      backend: SyncBackend(
        send: (entry, _) async {
          server.handle(entry);
          return const SendAccepted();
        },
      ),
      feeds: const [],
    );
    await device.sync.add(sell, const Sale('s1', 'a', 2));
    await settleAll();
    final sale = (await device.sync.read(sales, 's1'))!;
    expect([sale.isPending, sale.isAccepted], [false, true]);
    await device.crash();
    expect(await device.sync.readAll(sales), hasLength(1));
  });

  test('the server can give a record another ID', () async {
    server = ShopServer(assignsIds: true);
    final device = Device(server);
    await settleAll();
    server.beforeSend = () => throw ShopServer.offline;
    await device.sync.addGroup([
      productEdits.create(const Product('temp', stock: 10)),
    ]);
    await device.sync.edit(
      productEdits,
      'temp',
      (product) => product.copyWith(price: 7),
    );
    await device.sync.add(sell, const Sale('s1', 'temp', 2));
    expect(await device.stock('temp'), 8);
    server.beforeSend = null;
    await device.sync.syncNow();
    expect((await device.sync.status()).isDone, isTrue);
    expect(server.product('server 1')!.stock, 8);
    expect(server.product('server 1')!.price, 7);
    expect(await ids(device), ['server 1']);
    // A screen that still has the old ID.
    expect(await device.stock('temp'), 8);
    await device.sync.add(sell, const Sale('s2', 'temp', 3));
    await settleAll();
    expect(server.product('server 1')!.stock, 5);
    await device.crash();
    expect(await device.stock('temp'), 5);
  });

  test('changed records reach the app\'s own tables', () async {
    server.put(const Product('a', stock: 10));
    final table = <String, int>{};
    var fails = false;
    final projected = SyncCollection<Product>(
      name: 'products',
      id: (product) => product.id,
      toJson: (product) => product.toJson(),
      fromJson: Product.fromJson,
      project: (scope, changes) async {
        expect(scope, alice);
        if (fails) throw const FormatException('no table');
        changes.forEach(
          (id, product) =>
              product == null ? table.remove(id) : table[id] = product.stock,
        );
      },
    );
    final client = DataClient(scope: alice);
    final sync = SyncEngine(
      client,
      store: MemorySyncStore(),
      backend: server.backend(),
      collections: [projected, sales],
      operations: [sell],
      feeds: everything,
    );
    addTearDown(() async {
      await sync.close();
      await client.close();
    });
    await sync.syncNow();
    expect(table, {'a': 10});
    server.beforeSend = () => throw ShopServer.offline;
    await sync.add(sell, const Sale('s1', 'a', 11));
    expect(table, {'a': -1});
    fails = true;
    await expectLater(
      sync.add(sell, const Sale('s2', 'a')),
      throwsA(isA<StorageFailure>()),
    );
    fails = false;
    expect(await sync.outbox(), hasLength(1), reason: 'both or none');
    server.beforeSend = null;
    await sync.syncNow();
    expect(table, {'a': 10}, reason: 'the sale was refused');
    server.remove('a');
    await sync.syncNow();
    expect(table, isEmpty);
  });

  group('a query', () {
    test('shows records, and what is saved without a connection', () async {
      server
        ..put(const Product('a', stock: 10))
        ..beforePull = () => throw ShopServer.offline;
      final device = Device(server);
      final states = <DataSnapshot<List<SyncRecord<Product>>>>[];
      device.client
          .watch(device.sync.query(products))
          .listen(states.add, onError: (_) {});
      for (var i = 0; i < 5; i++) {
        await device.advance(const Duration(seconds: 1));
      }
      expect(states.last.value, isA<Absent<List<SyncRecord<Product>>>>());
      expect(states.last.failure, isA<TransportFailure>());
      server.beforePull = null;
      device.client.revalidate();
      await device.advance(const Duration(minutes: 1));
      expect(states.last.valueOrNull!.single.value.stock, 10);
      await device.sync.add(sell, const Sale('s1', 'a', 2));
      await settleAll();
      expect(states.last.valueOrNull!.single.value.stock, 8);
    });

    test('does not block the requests it waits for', () async {
      server.put(const Product('a', stock: 10));
      final client = DataClient(
        scope: alice,
        config: const ClientConfig(
          maxConcurrentReads: 1,
          maxConcurrentMutations: 1,
        ),
      );
      final sync = SyncEngine(
        client,
        store: MemorySyncStore(),
        backend: server.backend(),
        collections: [products, sales],
        operations: [sell],
        feeds: everything,
      );
      final list = await client
          .fetch(sync.query(products))
          .timeout(const Duration(seconds: 5));
      expect(list.single.id, 'a');
      await sync.close();
      await client.close();
    });
  });
}
