import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  const a = Product('a', name: 'Tea', price: 100, stock: 10);
  late ShopServer server;
  setUp(() => server = ShopServer()..put(a));

  /// Edits the product here while [change] happens on another device.
  Future<(Device, OutboxEntry)> clash(
    RecordEdits<Product> edits,
    Product Function(Product product) edit,
    void Function() change, {
    SyncPolicy policy = const SyncPolicy(pullInterval: null),
  }) async {
    final device = Device(server, policy: policy);
    await settleAll();
    server.beforeSend = () => throw ShopServer.offline;
    final entry = (await device.sync.edit(edits, 'a', edit))!;
    change();
    server.beforeSend = null;
    await device.sync.syncNow();
    return (device, entry);
  }

  Product setPrice(Product product) => product.copyWith(price: 120);

  test('an edit sends only what changed', () async {
    final device = Device(server);
    await settleAll();
    final entry = (await device.sync.edit(productEdits, 'a', setPrice))!;
    expect(entry.operations.single.input, {
      'kind': 'change',
      'id': 'a',
      'fields': {'price': 120},
    });
    expect(entry.revisionOf(products.ref('a')), 1);
    expect(await device.sync.edit(productEdits, 'a', setPrice), isNull);
    await settleAll();
    expect(server.product('a')!.price, 120);
    expect((await device.sync.status()).isDone, isTrue);
  });

  test('records can be added and removed', () async {
    final device = Device(server);
    await settleAll();
    await device.sync.add(
      productEdits.operation,
      productEdits.create(const Product('b', name: 'Coffee')).input,
    );
    expect((await device.sync.read(products, 'b'))!.isAccepted, isFalse);
    await settleAll();
    expect(server.product('b')!.name, 'Coffee');
    expect((await device.sync.read(products, 'b'))!.isAccepted, isTrue);
    await device.sync.addGroup([productEdits.remove('a')]);
    expect(await device.sync.read(products, 'a'), isNull);
    await settleAll();
    expect(server.product('a'), isNull);
    expect(await device.sync.readAll(products), hasLength(1));
  });

  test('is kept until somebody decides, with both versions', () async {
    final (device, entry) = await clash(
      productEdits,
      setPrice,
      () => server.put(a.copyWith(price: 90)),
    );
    final saved = (await device.sync.entry(entry.id))!;
    expect(saved.status, OutboxStatus.conflict);
    expect(saved.theirs.single.data!['price'], 90);
    expect((await device.sync.status()).needsAttention, 1);
    expect(server.product('a')!.price, 90);
    await device.crash();
    expect((await device.sync.entry(entry.id))!.status, OutboxStatus.conflict);

    final mine = (await device.sync.resolve(entry.id, keepMine: true))!;
    expect(mine.id, isNot(entry.id), reason: 'the content is another one');
    expect(mine.revisionOf(products.ref('a')), 2);
    await settleAll();
    expect(server.product('a')!.price, 120);
    expect((await device.sync.status()).isDone, isTrue);
  });

  test('keeping theirs gives up the write', () async {
    final (device, entry) = await clash(
      productEdits,
      setPrice,
      () => server.put(a.copyWith(price: 90)),
    );
    await device.sync.resolve(entry.id, keepMine: false);
    await settleAll();
    final record = (await device.sync.read(products, 'a'))!;
    expect(record.value.price, 90);
    expect(record.isPending, isFalse);
    expect(server.product('a')!.price, 90);
  });

  test('a third version can take the place of both', () async {
    final (device, entry) = await clash(
      productEdits,
      setPrice,
      () => server.put(a.copyWith(price: 90)),
    );
    final theirs = Product.fromJson(
      (await device.sync.entry(entry.id))!.theirs.single.data!,
    );
    final next = await device.sync.replace(entry.id, [
      productEdits.change(theirs, theirs.copyWith(price: 105)),
    ]);
    await settleAll();
    expect((await device.sync.entry(entry.id))!.replacedBy, next.id);
    expect(server.product('a')!.price, 105);
  });

  test('a sale goes through while an edit has a conflict', () async {
    final (device, _) = await clash(
      productEdits,
      setPrice,
      () => server.put(a.copyWith(price: 90)),
    );
    final waiting = (await device.sync.edit(
      productEdits,
      'a',
      (product) => product.copyWith(name: 'Green tea'),
    ))!;
    await device.sync.add(sell, const Sale('s1', 'a', 3));
    await settleAll();
    expect(server.product('a')!.stock, 7);
    expect(
      (await device.sync.entry(waiting.id))!.status,
      OutboxStatus.waiting,
      reason: 'edits keep their order',
    );
  });

  test('different fields can be merged', () async {
    final (device, entry) = await clash(
      mergedEdits,
      setPrice,
      () => server.put(a.copyWith(name: 'Green tea')),
    );
    await settleAll();
    final product = server.product('a')!;
    expect([product.name, product.price], ['Green tea', 120]);
    expect((await device.sync.entry(entry.id))!.status, OutboxStatus.replaced);
    expect((await device.sync.status()).isDone, isTrue);
  });

  test('the same field is not merged, unless both agree', () async {
    final (device, entry) = await clash(
      mergedEdits,
      setPrice,
      () => server.put(a.copyWith(price: 90)),
    );
    expect((await device.sync.entry(entry.id))!.status, OutboxStatus.conflict);
    server = ShopServer()..put(a);
    final (same, _) = await clash(
      mergedEdits,
      setPrice,
      () => server.put(a.copyWith(price: 120, stock: 4)),
    );
    await settleAll();
    expect((await same.sync.status()).isDone, isTrue);
    expect(server.product('a')!.stock, 4);
  });

  for (final (name, edits) in [
    ('merge', mergedEdits),
    ('force', forcedEdits),
  ]) {
    test('a removed record is never brought back by $name', () async {
      final (device, entry) = await clash(
        edits,
        setPrice,
        () => server.remove('a'),
      );
      final saved = (await device.sync.entry(entry.id))!;
      expect(saved.status, OutboxStatus.conflict);
      expect(saved.theirs.single.data, isNull);
      expect(await device.sync.read(products, 'a'), isNull);
    });
  }

  test('mine or theirs can win without asking', () async {
    var (device, entry) = await clash(
      forcedEdits,
      setPrice,
      () => server.put(a.copyWith(price: 90)),
    );
    await settleAll();
    expect(server.product('a')!.price, 120);
    server = ShopServer()..put(a);
    (device, entry) = await clash(
      modestEdits,
      setPrice,
      () => server.put(a.copyWith(price: 90)),
    );
    expect(server.product('a')!.price, 90);
    expect((await device.sync.entry(entry.id))!.status, OutboxStatus.discarded);
    expect((await device.sync.read(products, 'a'))!.value.price, 90);
  });

  test('settling without asking ends after some rounds', () async {
    final device = Device(
      server,
      policy: const SyncPolicy(maxResolutions: 3, pullInterval: null),
    );
    await settleAll();
    var price = 0;
    server.beforeSend = () => server.put(a.copyWith(price: ++price));
    await device.sync.edit(
      forcedEdits,
      'a',
      (product) => product.copyWith(name: 'Mine'),
    );
    await settleAll();
    expect(price, 4);
    expect((await device.sync.status()).counts[OutboxStatus.conflict], 1);
  });

  group('edits after each other', () {
    test('are no conflict with themselves', () async {
      for (final returns in [true, false]) {
        server = ShopServer(returnsRecords: returns)..put(a);
        final device = Device(server);
        await settleAll();
        server.beforeSend = () => throw ShopServer.offline;
        for (var i = 1; i <= 4; i++) {
          await device.sync.edit(
            returns ? productEdits : mergedEdits,
            'a',
            (product) => product.copyWith(price: i),
          );
        }
        server.beforeSend = null;
        await device.sync.syncNow();
        expect((await device.sync.status()).isDone, isTrue);
        expect(server.product('a')!.price, 4);
      }
    });

    test('a refused one leaves the later one, on the right base', () async {
      final device = Device(server);
      await settleAll();
      server.beforeSend = () => throw ShopServer.offline;
      final first = (await device.sync.edit(productEdits, 'a', setPrice))!;
      await device.sync.edit(
        productEdits,
        'a',
        (product) => product.copyWith(name: 'Green tea'),
      );
      var calls = 0;
      server.beforeSend = () {
        if (++calls == 1) throw const RejectedFailure(code: 'too_much');
      };
      await device.sync.syncNow();
      expect((await device.sync.entry(first.id))!.failureCode, 'too_much');
      final product = server.product('a')!;
      expect([product.name, product.price], ['Green tea', 100]);
      final shown = (await device.sync.read(products, 'a'))!.value;
      expect([shown.name, shown.price], ['Green tea', 100]);
    });

    test('merge when a sale is in between', () async {
      final device = Device(server);
      await settleAll();
      server.beforeSend = () => throw ShopServer.offline;
      await device.sync.edit(mergedEdits, 'a', setPrice);
      await device.sync.add(sell, const Sale('s1', 'a'));
      await device.sync.edit(
        mergedEdits,
        'a',
        (product) => product.copyWith(price: 130, stock: product.stock + 5),
      );
      server
        ..beforeSend = null
        ..put(a.copyWith(name: 'Green tea'));
      await device.sync.syncNow();
      expect((await device.sync.status()).isDone, isTrue);
      expect(server.product('a')!.toJson(), {
        'id': 'a',
        'name': 'Green tea',
        'price': 130,
        'stock': 14,
      });
    });

    test('do not take a newer revision for their own', () async {
      final device = Device(server);
      await settleAll();
      server
        ..beforePull = (() => throw ShopServer.offline)
        ..afterSend = () => throw ShopServer.interrupted;
      final first = (await device.sync.edit(productEdits, 'a', setPrice))!;
      await settleAll();
      server.beforeSend = () => throw ShopServer.offline;
      final second = (await device.sync.edit(
        productEdits,
        'a',
        (product) => product.copyWith(price: 130),
      ))!;
      // The change log holds only the last version, by somebody else.
      final theirs = server.put(server.product('a')!.copyWith(price: 90));
      await device.sync.receive([
        RemoteRecord(
          theirs.ref,
          theirs.data!,
          revision: theirs.revision,
          writes: {first.id},
        ),
      ]);
      expect(
        (await device.sync.entry(first.id))!.status,
        OutboxStatus.confirmed,
      );
      server
        ..beforeSend = null
        ..afterSend = null;
      await device.sync.syncNow();
      expect(
        (await device.sync.entry(second.id))!.status,
        OutboxStatus.conflict,
      );
      expect(server.product('a')!.price, 90);
    });

    test('do not hide a change by someone else in between', () async {
      final device = Device(server);
      await settleAll();
      server.beforeSend = () => throw ShopServer.offline;
      // The sale does not check the revision, so it cannot vouch for the edit.
      await device.sync.add(sell, const Sale('s1', 'a'));
      final edit = (await device.sync.edit(productEdits, 'a', setPrice))!;
      server.put(a.copyWith(price: 90));
      server.beforeSend = null;
      await device.sync.syncNow();
      expect((await device.sync.entry(edit.id))!.status, OutboxStatus.conflict);
      expect(server.product('a')!.price, 90);
      expect(server.product('a')!.stock, 9);
    });
  });

  test('what waited for a conflict goes on with its successor', () async {
    final (device, entry) = await clash(
      productEdits,
      setPrice,
      () => server.put(a.copyWith(price: 90)),
    );
    final payment = await device.sync.add(
      pay,
      {'amount': 1},
      after: {entry.id},
    );
    await settleAll();
    expect((await device.sync.entry(payment.id))!.status, OutboxStatus.waiting);
    await device.sync.resolve(entry.id, keepMine: true);
    await settleAll();
    expect(
      (await device.sync.entry(payment.id))!.status,
      OutboxStatus.confirmed,
    );
  });

  test('only what is allowed in a state can be done', () async {
    final device = Device(server);
    await settleAll();
    final entry = await device.sync.add(sell, const Sale('s1', 'a'));
    await settleAll();
    for (final action in [
      () => device.sync.resolve(entry.id, keepMine: true),
      () => device.sync.retry(entry.id),
      () => device.sync.settle(entry.id, applied: true),
      () => device.sync.replace(entry.id, [sell(const Sale('s1', 'a'))]),
      () => device.sync.discard('nothing'),
      () => device.sync.edit(productEdits, 'nothing', setPrice),
    ]) {
      await expectLater(action(), throwsA(isA<ConfigurationFailure>()));
    }
  });
}
