import 'dart:math';

import 'package:test/test.dart';

import 'support/harness.dart';

/// Several devices use one server over a bad network, and are killed now and
/// then. In the end nothing may be lost, done twice, or shown wrongly.
void main() {
  test('edits of one device are never a conflict with each other', () async {
    for (var seed = 0; seed < 60; seed++) {
      await _runAlone(Random(seed));
    }
  });

  for (final (name, namesWrites, returnsRecords, batch) in [
    ('that tells everything', true, true, 1),
    ('that takes batches', true, true, 4),
    ('without records in its answers', true, false, 3),
    ('that does not name writes', false, true, 1),
    ('that says as little as possible', false, false, 1),
  ]) {
    test('devices agree in the end, with a server $name', () async {
      for (var seed = 0; seed < 40; seed++) {
        await _run(
          Random(seed),
          ShopServer(namesWrites: namesWrites, returnsRecords: returnsRecords),
          batch,
          'seed $seed',
        );
      }
    });
  }
}

/// One device alone never has a conflict, whatever happens to its own edits.
Future<void> _runAlone(Random random) async {
  final server = ShopServer(namesWrites: random.nextBool())
    ..put(const Product('a', name: 'n', price: 1, stock: 5));
  final refused = <String>{};
  final backend = server.backend();
  var isConnected = true;
  var isEnding = false;
  final device = Device(
    server,
    backend: SyncBackend(
      send: (entry, context) async {
        if (!isConnected) throw ShopServer.offline;
        if (server.receipts[entry.id] == null &&
            (refused.contains(entry.id) || random.nextInt(8) == 0)) {
          refused.add(entry.id);
          return const SendRefused('no');
        }
        final result = await backend.send!(entry, context);
        if (!isEnding && random.nextInt(5) == 0) throw ShopServer.interrupted;
        return result;
      },
      pull: backend.pull,
      remembersFor: const Duration(days: 1),
    ),
  );
  await settleAll();
  final done = <int>{};
  for (var i = 2; i < 40; i++) {
    isConnected = random.nextInt(4) == 0;
    await device.sync.edit(
      productEdits,
      'a',
      (p) => i.isEven ? p.copyWith(price: i) : p.copyWith(name: 'n$i'),
    );
    switch (random.nextInt(8)) {
      case 0:
        final waiting = await device.sync.outbox(
          statuses: {OutboxStatus.waiting},
        );
        if (waiting.isEmpty) break;
        await device.sync.discard(waiting[random.nextInt(waiting.length)].id);
      case 1:
        await device.crash(downtime: const Duration(minutes: 1));
      case 2 || 3:
        await device.advance(const Duration(seconds: 5));
      default:
        await settle();
    }
    done.add((await device.sync.status()).counts[OutboxStatus.conflict] ?? 0);
  }
  isConnected = isEnding = true;
  for (var i = 0; i < 6; i++) {
    await device.sync.syncNow();
    await device.advance(const Duration(minutes: 3));
  }
  done.add((await device.sync.status()).counts[OutboxStatus.conflict] ?? 0);
  expect(done, {0});
  expect((await device.sync.status()).unsent, 0);
  expect(
    '${(await device.sync.read(products, 'a'))!.value}',
    '${server.product('a')}',
  );
  await device.sync.close();
  await device.client.close();
}

Future<void> _run(
  Random random,
  ShopServer server,
  int maxBatch,
  String reason,
) async {
  bool chance(int percent) => random.nextInt(100) < percent;
  for (var i = 0; i < 3; i++) {
    server.put(Product('p$i', name: 'n', price: 10, stock: 12));
  }
  server.pageSize = 1 + random.nextInt(6);
  var isGood = false;
  void maybeFail() {
    if (isGood) return;
    if (chance(15)) throw ShopServer.offline;
    if (chance(15)) throw ShopServer.interrupted;
  }

  server
    ..beforeSend = maybeFail
    ..afterSend = maybeFail
    ..beforePull = maybeFail;
  final devices = [
    for (var i = 0; i < 2; i++)
      Device(
        server,
        backend: server.backend(maxBatch: maxBatch),
        policy: SyncPolicy(
          maxRequests: 1 + random.nextInt(2),
          pullInterval: const Duration(minutes: 1),
        ),
      ),
  ];
  // The entries that were added, by the sale they stand for.
  final sold = <String, int>{};
  var sale = 0;
  for (var step = 0; step < 40; step++) {
    final device = devices[random.nextInt(2)];
    final sync = device.sync;
    final product = 'p${random.nextInt(3)}';
    switch (random.nextInt(12)) {
      case 0 || 1 || 2 || 3:
        final id = 's${sale++}';
        final count = 1 + random.nextInt(3);
        await sync.add(sell, Sale(id, product, count), id: id);
        sold[id] = count;
      case 4 || 5:
        if (await sync.read(products, product) == null) break;
        await sync.edit(
          [productEdits, mergedEdits, forcedEdits, modestEdits][random.nextInt(
            4,
          )],
          product,
          (p) =>
              chance(50) ? p.copyWith(price: step) : p.copyWith(name: 'n$step'),
        );
      case 6:
        await device.crash(downtime: Duration(seconds: random.nextInt(120)));
      case 7:
        final open = await sync.outbox(statuses: {OutboxStatus.conflict});
        if (open.isEmpty) break;
        await sync.resolve(open.first.id, keepMine: chance(50));
      case 8:
        if (chance(30)) server.oldestCursor = server.log.length;
      case 9:
        await device.advance(Duration(seconds: random.nextInt(60)));
      default:
        for (var i = random.nextInt(4); i > 0; i--) {
          await settle();
        }
    }
  }

  isGood = true;
  for (final device in devices) {
    // Settle what is left, until there is nothing to decide.
    for (var round = 0; round < 12; round++) {
      await device.sync.syncNow();
      await device.advance(const Duration(minutes: 3));
      for (final entry in await device.sync.outbox(
        statuses: {OutboxStatus.conflict},
      )) {
        await device.sync.resolve(entry.id, keepMine: true);
      }
    }
  }
  for (final device in devices) {
    await device.sync.syncNow();
    await settleAll();
  }

  expect(
    server.applied.toSet(),
    hasLength(server.applied.length),
    reason: '$reason: nothing is done twice',
  );
  final outcomes = <String, OutboxStatus>{};
  for (final device in devices) {
    final entries = await device.sync.outbox();
    for (final entry in entries) {
      expect(
        entry.status,
        isNot(
          isIn([
            OutboxStatus.waiting,
            OutboxStatus.sending,
            OutboxStatus.uncertain,
            OutboxStatus.conflict,
          ]),
        ),
        reason: '$reason: ${entry.operations.first.name} is finished',
      );
      outcomes[entry.id] = entry.status;
      expect(
        entry.status == OutboxStatus.confirmed,
        server.applied.contains(entry.id),
        reason: '$reason: ${entry.id} has the outcome that the server has',
      );
    }
  }
  expect(
    outcomes.keys,
    containsAll(sold.keys),
    reason: '$reason: no sale is lost',
  );
  final confirmed = sold.keys.where(
    (id) => outcomes[id] == OutboxStatus.confirmed,
  );
  final left = [for (var i = 0; i < 3; i++) server.product('p$i')!.stock];
  expect(
    36 - left.reduce((a, b) => a + b),
    confirmed.fold(0, (sum, id) => sum + sold[id]!),
    reason: '$reason: the stock matches the sales',
  );
  for (final device in devices) {
    for (var i = 0; i < 3; i++) {
      final record = (await device.sync.read(products, 'p$i'))!;
      expect(
        '${record.value}',
        '${server.product('p$i')}',
        reason: '$reason: every device shows what the server has',
      );
      expect(record.isPending, isFalse, reason: reason);
    }
    expect(
      (await device.sync.readAll(sales)).map((record) => record.id).toSet(),
      confirmed.toSet(),
      reason: reason,
    );
    await device.sync.close();
    await device.client.close();
  }
}
