import 'dart:async';

import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late ShopServer server;
  setUp(() => server = ShopServer()..put(const Product('a', stock: 10)));

  test('writes of one user are never sent as another', () async {
    final scopes = <DataScope>[];
    final device = Device(server);
    device.backend = SyncBackend(
      send: (entry, context) async {
        scopes.add(context.scope);
        server.beforeSend?.call();
        return server.handle(entry);
      },
      pull: server.pull,
      remembersFor: const Duration(days: 1),
    );
    server.beforeSend = () => throw ShopServer.offline;
    await device.crash();
    final entry = await device.sync.add(sell, const Sale('s1', 'a', 2));
    await device.client.changeScope(bob);
    server.beforeSend = null;
    await settleAll();
    await device.sync.syncNow();
    expect(server.applied, isEmpty);
    expect(await device.sync.outbox(), isEmpty);
    expect(await device.stock('a'), 10, reason: 'the sale is not shown');
    await device.crash();
    expect(server.applied, isEmpty);

    expect(await device.sync.unfinished(alice), hasLength(1));
    await device.client.changeScope(alice);
    await settleAll();
    expect(server.applied, [entry.id]);
    expect(scopes.toSet(), {alice});
    expect(await device.sync.unfinished(alice), isEmpty);
  });

  test('an answer for the last user is saved for that user only', () async {
    final answer = Completer<void>();
    final device = Device(server);
    device.backend = SyncBackend(
      send: (entry, _) async {
        final result = server.handle(entry);
        await answer.future;
        return result;
      },
      pull: server.pull,
      remembersFor: const Duration(days: 1),
    );
    await device.crash();
    final entry = await device.sync.add(sell, const Sale('s1', 'a', 2));
    await settleAll();
    await device.client.changeScope(bob);
    answer.complete();
    await settleAll();
    expect(await device.sync.outbox(), isEmpty);
    expect(await device.sync.read(sales, 's1'), isNotNull, reason: 'pulled');
    await device.client.changeScope(alice);
    await settleAll();
    expect(server.applied, [entry.id]);
    expect((await device.sync.entry(entry.id))!.status, OutboxStatus.confirmed);
  });

  for (final writes in [true, false]) {
    final name = writes ? 'writes' : 'reads';
    test('$name of two users are not mixed up, whenever one leaves', () async {
      final leftBefore = <bool>{};
      for (var steps = 0; steps < 250; steps++) {
        final device = Device(server);
        final asked = <DataScope>[];
        device.backend = SyncBackend(
          send: (entry, context) async {
            if (writes) asked.add(context.scope);
            return const SendAccepted();
          },
          // Each user sees only a product with their name.
          pull: (feed, cursor, context) async {
            if (!writes) asked.add(context.scope);
            final id = context.scope.principal;
            return PullPage([
              RemoteRecord(products.ref(id), Product(id).toJson()),
            ], cursor: 'end');
          },
        );
        await device.crash();
        asked.clear();
        writes
            ? device.sync.add(sell, const Sale('s1', 'a')).ignore()
            : device.sync.syncNow().ignore();
        for (var i = 0; i < steps; i++) {
          await null;
        }
        leftBefore.add(asked.isEmpty);
        await device.client.changeScope(bob);
        await settleAll();
        if (writes) expect(asked, everyElement(alice), reason: '$steps steps');
        for (final scope in [alice, bob]) {
          final records = await device.store.read(
            (reader) => reader.records(scope, 'products'),
          );
          expect(
            records.where((r) => r.accepted != null).map((r) => r.ref.id),
            [scope.principal],
            reason: '$steps steps',
          );
        }
      }
      expect(leftBefore, {true, false}, reason: 'before and after a request');
    });
  }

  test('a page for the last user is not saved', () async {
    final page = Completer<void>();
    final device = Device(server);
    await settleAll();
    var isFirst = true;
    device.backend = SyncBackend(
      send: (entry, _) async => server.handle(entry),
      pull: (feed, cursor, context) async {
        final result = await server.pull(feed, cursor, context);
        if (isFirst) {
          isFirst = false;
          await page.future;
        }
        return result;
      },
    );
    await device.crash();
    server.put(const Product('b'));
    await device.client.changeScope(bob);
    page.complete();
    await settleAll();
    final records = await device.store.read(
      (reader) => reader.records(alice, 'products'),
    );
    expect(records.map((record) => record.ref.id), ['a']);
    expect(await device.sync.readAll(products), hasLength(2));
  });

  test('streams end when the scope changes', () async {
    final device = Device(server);
    await settleAll();
    final errors = <Object>[];
    var ended = 0;
    for (final stream in <Stream<Object?>>[
      device.sync.watch(products, 'a'),
      device.sync.watchAll(products),
      device.sync.watchOutbox(),
      device.sync.watchStatus(),
    ]) {
      stream.listen(null, onError: errors.add, onDone: () => ended++);
    }
    await settleAll();
    await device.client.changeScope(bob);
    await settleAll();
    expect(errors, everyElement(isA<ScopeChangedFailure>()));
    expect(errors, hasLength(4));
    expect(ended, 4);
  });

  test('data is removed only if nothing gets lost', () async {
    server.beforeSend = () => throw ShopServer.offline;
    final device = Device(server);
    await device.sync.add(sell, const Sale('s1', 'a'));
    await settleAll();
    await device.client.changeScope(bob);
    await expectLater(
      device.sync.clear(alice),
      throwsA(isA<ConfigurationFailure>()),
    );
    expect(await device.sync.unfinished(alice), hasLength(1));
    await device.sync.clear(alice, discardUnfinished: true);
    expect(await device.sync.unfinished(alice), isEmpty);
    await settleAll();
    expect(await device.sync.readAll(products), hasLength(1));
    await device.client.changeScope(alice);
    server.beforeSend = null;
    await settleAll();
    expect(server.received, isEmpty);
    expect(await device.stock('a'), 10, reason: 'loaded again');
    await device.sync.clear(alice);
    await settleAll();
    expect(await device.stock('a'), 10);
  });

  test('a listener that is paused gets only the newest state', () async {
    final device = Device(server);
    await settleAll();
    final seen = <int>[];
    final subscription = device.sync
        .watch(products, 'a')
        .listen((record) => seen.add(record!.value.stock), onError: (_) {});
    await settleAll();
    subscription.pause();
    for (var i = 0; i < 5; i++) {
      await device.sync.add(sell, Sale('s$i', 'a'));
      await settleAll();
    }
    subscription.resume();
    await settleAll();
    expect(seen, [10, 5]);
    await subscription.cancel();
  });

  test('nothing works after closing, and nothing stays', () async {
    final device = Device(server);
    final done = expectLater(
      device.sync.syncNow(),
      throwsA(isA<ClosedFailure>()),
    );
    await device.sync.close();
    await done;
    await device.sync.close();
    await expectLater(
      device.sync.add(sell, const Sale('s1', 'a')),
      throwsA(isA<ClosedFailure>()),
    );
    await expectLater(
      device.sync.watchStatus(),
      emitsInOrder([emitsError(isA<ClosedFailure>()), emitsDone]),
    );
    await settleAll();
    expect(device.clock.activeTimers, 0);
  });

  test('closing waits for reads that a listener began', () async {
    final device = Device(server);
    await settleAll();
    final gate = Completer<void>();
    var isReading = false;
    device.hooked.beforeRead = () {
      isReading = true;
      return gate.future;
    };
    final listener = device.sync.watchOutbox().listen(
      (_) {},
      onError: (Object _) {},
    );
    await settleAll();
    expect(isReading, isTrue);
    var isClosed = false;
    final closing = device.sync.close().then((_) => isClosed = true);
    await settleAll();
    expect(isClosed, isFalse);
    gate.complete();
    await closing;
    await listener.cancel();
  });
}
