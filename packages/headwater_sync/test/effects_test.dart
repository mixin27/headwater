import 'dart:math';

import 'package:test/test.dart';

import 'support/harness.dart';

/// A server that saves a sale in two parts and changes the stock later.
final class _SlowServer {
  int stock = 100;
  int _revision = 1;
  final List<RemoteRecord> _log = [];
  final Set<String> _receipts = {};
  final Set<String> _complete = {};

  /// Sales whose effect on the stock is still to come.
  final List<Sale> _late = [];
  final Map<String, String> _entries = {};
  int applied = 0;

  /// Whether the next cursor is refused.
  bool isExpired = false;

  /// What happens to a request: it is lost, breaks after the first part, or its
  /// answer is lost.
  String? Function()? trouble;

  void start() => _log.add(
    RemoteRecord(products.ref('a'), Product('a', stock: stock).toJson()),
  );

  SyncBackend get backend => SyncBackend(
    send: (entry, _) async {
      const lost = TransportFailure(TransportProblem.interrupted);
      final problem = trouble?.call();
      if (problem == 'lost') throw lost;
      final sale = Sale.fromJson(entry.operations.single.input);
      if (_receipts.add(sale.id)) {
        _entries[sale.id] = entry.id;
        _log.add(
          RemoteRecord(
            sales.ref(sale.id),
            sale.toJson(),
            effectsOf: {entry.id},
          ),
        );
      }
      if (problem == 'part') throw lost;
      if (_complete.add(sale.id)) _late.add(sale);
      if (problem == 'answer') throw lost;
      return const SendAccepted(isEffectPending: true);
    },
    pull: (_, cursor, _) async {
      if (cursor != null && isExpired) {
        isExpired = false;
        return const PullPage.expired();
      }
      final from = int.parse(cursor ?? '0');
      final to = min(from + 2, _log.length);
      return PullPage(
        _log.sublist(from, to),
        cursor: '$to',
        hasMore: to < _log.length,
      );
    },
    remembersFor: const Duration(days: 1),
  );

  /// Applies the oldest sale. Another till can sell in between.
  void applyOne({bool namesIt = true}) {
    if (_late.isEmpty) return;
    final sale = _late.removeAt(0);
    applied++;
    stock -= sale.count;
    _log.add(
      RemoteRecord(
        products.ref('a'),
        Product('a', stock: stock).toJson(),
        revision: ++_revision,
        effectsOf: {if (namesIt) _entries[sale.id]!},
      ),
    );
  }
}

void main() {
  const policy = SyncPolicy(pullInterval: Duration(minutes: 1));
  late _SlowServer server;
  setUp(() => server = _SlowServer()..start());

  Device till() =>
      Device(ShopServer(), backend: server.backend, policy: policy);

  test('a late effect is not missing on screen meanwhile', () async {
    final device = till();
    await settleAll();
    final seen = <int>[];
    final listener = device.sync
        .watch(products, 'a')
        .listen((record) => seen.add(record!.value.stock));
    await settleAll();
    final entry = await device.sync.add(sell, const Sale('s1', 'a'));
    await settleAll();
    expect((await device.sync.entry(entry.id))!.status, OutboxStatus.confirmed);
    for (var i = 0; i < 5; i++) {
      await device.advance(const Duration(minutes: 1));
      expect(await device.stock('a'), 99);
    }
    server.applyOne();
    await device.advance(const Duration(minutes: 2));
    expect(await device.stock('a'), 99);
    expect((await device.sync.read(products, 'a'))!.isPending, isFalse);
    expect(seen.toSet(), {100, 99});
    expect(seen.skipWhile((stock) => stock == 100).toSet(), {99});
    await listener.cancel();
  });

  test('the wait ends after a while, also without an interval', () async {
    final device = Device(ShopServer(), backend: server.backend);
    await settleAll();
    await device.sync.add(sell, const Sale('s1', 'a'));
    await settleAll();
    await device.advance(const Duration(minutes: 9));
    expect(await device.stock('a'), 99);
    // The server refused it later, for example.
    await device.advance(const Duration(minutes: 2));
    expect(await device.stock('a'), 100);
    expect(device.clock.activeTimers, 0);
  });

  test('the wait goes on after a restart', () async {
    final device = till();
    await settleAll();
    await device.sync.add(sell, const Sale('s1', 'a'));
    await settleAll();
    await device.crash(downtime: const Duration(minutes: 5));
    expect(await device.stock('a'), 99);
    await device.crash(downtime: const Duration(minutes: 6));
    await device.advance(const Duration(minutes: 2));
    expect(await device.stock('a'), 100);
  });

  test('a clock that was wrong does not make it wait forever', () async {
    final device = till();
    await settleAll();
    device.clock.shiftWallClock(const Duration(days: 365));
    await device.sync.add(sell, const Sale('s1', 'a'));
    await settleAll();
    device.clock.shiftWallClock(const Duration(days: -365));
    await device.advance(const Duration(minutes: 2));
    expect(await device.stock('a'), 100);
  });

  test('a part of a write does not stop the rest from being sent', () async {
    final device = till();
    await settleAll();
    final problems = ['part', 'answer'];
    server.trouble = () => problems.isEmpty ? null : problems.removeAt(0);
    final entry = await device.sync.add(sell, const Sale('s1', 'a', 2));
    await settleAll();
    server.applyOne();
    await device.sync.syncNow();
    await device.advance(const Duration(minutes: 5));
    expect(problems, isEmpty);
    expect(await device.stock('a'), 98);
    expect((await device.sync.entry(entry.id))!.status, OutboxStatus.confirmed);
    server.applyOne();
    await device.advance(const Duration(minutes: 2));
    expect(await device.stock('a'), 98);
    expect(server.stock, 98);
  });

  test('all records without the rest prove nothing', () async {
    final log = [RemoteRecord(products.ref('a'), const Product('a').toJson())];
    var tries = 0;
    final device = Device(
      ShopServer(),
      policy: policy,
      backend: SyncBackend(
        send: (entry, _) async {
          if (++tries == 1) {
            log.add(
              RemoteRecord(
                products.ref('a'),
                const Product('a', price: 5).toJson(),
                effectsOf: {entry.id},
              ),
            );
          }
          if (tries < 4) {
            throw const TransportFailure(TransportProblem.interrupted);
          }
          return const SendAccepted();
        },
        pull: (_, cursor, _) async => PullPage(
          log.sublist(int.parse(cursor ?? '0')),
          cursor: '${log.length}',
        ),
        remembersFor: const Duration(days: 1),
      ),
    );
    await settleAll();
    final entry = await device.sync.edit(
      productEdits,
      'a',
      (product) => product.copyWith(price: 5),
    );
    await settleAll();
    await device.sync.syncNow();
    await device.sync.syncNow();
    expect(tries, 3);
    expect((await device.sync.entry(entry!.id))!.status, OutboxStatus.waiting);
    await device.advance(const Duration(minutes: 3));
    expect(tries, 4);
    expect((await device.sync.status()).isDone, isTrue);
  });

  test('a new copy that names an effect does not count it twice', () async {
    final device = till();
    await settleAll();
    await device.sync.add(sell, const Sale('s1', 'a'));
    await settleAll();
    server
      ..applyOne()
      ..isExpired = true;
    final seen = <int>[];
    final listener = device.sync
        .watch(products, 'a')
        .listen((record) => seen.add(record!.value.stock));
    await device.sync.syncNow();
    await settleAll();
    expect(server.isExpired, isFalse);
    expect(seen.toSet(), {99});
    expect((await device.sync.read(products, 'a'))!.isPending, isFalse);
    await listener.cancel();
  });

  test('the stock is right at every moment', () async {
    for (var seed = 0; seed < 60; seed++) {
      final random = Random(seed);
      server = _SlowServer()..start();
      final device = till();
      await settleAll();
      server.trouble = () =>
          const [null, null, 'lost', 'part', 'answer'][random.nextInt(5)];
      var expected = 100;
      var made = 0;
      for (var step = 0; step < 25; step++) {
        switch (random.nextInt(6)) {
          case 0 || 1:
            final count = 1 + random.nextInt(3);
            expected -= count;
            await device.sync.add(sell, Sale('s${made++}', 'a', count));
          case 2 || 3:
            server.applyOne();
          case 4:
            await device.advance(Duration(seconds: random.nextInt(50)));
          case 5:
            random.nextInt(4) == 0
                ? await device.crash()
                : await device.sync.syncNow();
        }
        for (var i = 0; i < random.nextInt(40); i++) {
          await settle();
        }
        expect(await device.stock('a'), expected, reason: '$seed, $step');
      }
      server.trouble = null;
      for (var i = 0; i < 6; i++) {
        await device.advance(const Duration(minutes: 1));
        while (server._late.isNotEmpty) {
          server.applyOne();
        }
      }
      expect(server.applied, made, reason: '$seed');
      expect(server.stock, expected, reason: '$seed');
      expect(await device.stock('a'), expected, reason: '$seed');
      expect((await device.sync.read(products, 'a'))!.isPending, isFalse);
      expect((await device.sync.status()).isDone, isTrue);
    }
  });

  group('a request that is refused', () {
    var isRefused = true;
    final sent = <List<String>>[];
    late ShopServer shop;
    setUp(() {
      isRefused = true;
      sent.clear();
      shop = ShopServer()..put(const Product('a', stock: 10));
    });

    Device deviceWith(
      SendResult? Function(OutboxEntry entry) answer, {
      int maxBatch = 8,
    }) => Device(
      shop,
      backend: SyncBackend.batched(
        maxBatch: maxBatch,
        sendAll: (entries, _) async {
          sent.add([for (final entry in entries) entry.id]);
          return {
            for (final entry in entries)
              entry.id:
                  (isRefused ? answer(entry) : null) ?? shop.handle(entry),
          };
        },
        pull: shop.pull,
        remembersFor: const Duration(days: 1),
      ),
    );

    test('keeps the writes, waits longer and says why', () async {
      final device = deviceWith((_) => const SendPostponed('APP_TOO_OLD'));
      await settleAll();
      for (var i = 0; i < 3; i++) {
        await device.sync.add(sell, Sale('s$i', 'a'), id: '$i');
      }
      for (var i = 0; i < 360; i++) {
        await device.advance(const Duration(seconds: 10));
      }
      expect(sent.length, inInclusiveRange(25, 75));
      final status = await device.sync.status();
      expect(status.unsent, 3);
      expect(status.needsAttention, 0);
      expect(
        status.failure,
        isA<RejectedFailure>().having((it) => it.code, 'code', 'APP_TOO_OLD'),
      );
      expect((await device.sync.entry('0'))!.attempts, 0);
      expect(await device.stock('a'), 7);
      isRefused = false;
      await device.sync.syncNow();
      expect(shop.applied, ['0', '1', '2']);
      expect((await device.sync.status()).failure, isNull);
    });

    test('is left alone for as long as the server says', () async {
      final device = deviceWith(
        (_) => const SendPostponed('CLOSED', retryAfter: Duration(hours: 1)),
      );
      await settleAll();
      await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      await device.advance(const Duration(minutes: 59));
      expect(sent, hasLength(1));
      await device.advance(const Duration(minutes: 2));
      expect(sent, hasLength(2));
    });

    test('holds up only its own write if others were answered', () async {
      final device = deviceWith(
        (entry) => entry.id == '0' ? const SendPostponed('LATER') : null,
      );
      await settleAll();
      await Future.wait([
        for (var i = 0; i < 3; i++)
          device.sync.add(sell, Sale('s$i', 'a'), id: '$i'),
      ]);
      await settleAll();
      expect(shop.applied, containsAll(['1', '2']));
      expect((await device.sync.entry('0'))!.status, OutboxStatus.waiting);
      isRefused = false;
      await device.advance(const Duration(minutes: 3));
      expect(shop.applied, hasLength(3));
    });

    test('can leave a write whose outcome is unknown', () async {
      final device = deviceWith((_) => const SendUncertain('IN_PARTS'));
      await settleAll();
      await device.sync.add(sell, const Sale('s1', 'a', 2), id: '1');
      await settleAll();
      await device.advance(const Duration(hours: 1));
      expect(sent, hasLength(1), reason: 'not sent again');
      final entry = (await device.sync.entry('1'))!;
      expect(entry.status, OutboxStatus.uncertain);
      expect(entry.failureCode, 'IN_PARTS');
      expect(await device.stock('a'), 8, reason: 'it stays on screen');
      final status = await device.sync.status();
      expect(status.needsAttention, 1);
      expect(status.failure, isNull);
      isRefused = false;
      await device.sync.settle('1', applied: false);
      await settleAll();
      expect(shop.applied, ['1']);
      expect((await device.sync.status()).isDone, isTrue);
    });
  });

  group('a download', () {
    late ShopServer shop;
    setUp(() {
      shop = ShopServer()..pageSize = 10;
      for (var i = 0; i < 45; i++) {
        shop.put(Product('p$i'));
      }
    });

    Device deviceWith({int? total}) => Device(
      shop,
      backend: SyncBackend(
        send: (entry, _) async => shop.handle(entry),
        pull: (feed, cursor, context) async {
          final page = await shop.pull(feed, cursor, context);
          return page.isExpired
              ? page
              : PullPage(
                  page.records,
                  cursor: page.cursor!,
                  hasMore: page.hasMore,
                  total: total,
                );
        },
      ),
    );

    test('says how far it is, also after a restart', () async {
      shop.beforePull = () {
        if (shop.pulls == 4) throw ShopServer.interrupted;
      };
      final device = deviceWith(total: 45);
      await settleAll();
      var progress = (await device.sync.status()).downloads['shop']!;
      expect((progress.records, progress.total), (30, 45));
      shop.beforePull = () => throw ShopServer.interrupted;
      await device.crash();
      progress = (await device.sync.status()).downloads['shop']!;
      expect((progress.records, progress.total), (30, null));

      final seen = <int>[];
      final listener = device.sync.watchStatus().listen(
        (status) => seen.add(status.downloads['shop']?.records ?? -1),
      );
      await settleAll();
      shop.beforePull = null;
      await device.sync.syncNow();
      await settleAll();
      expect(seen.first, 30);
      expect(seen.last, -1, reason: 'it is over');
      expect((await device.sync.readAll(products)), hasLength(45));
      await listener.cancel();
      // Reading changes is no download.
      shop.put(const Product('new'));
      shop.beforePull = () => throw ShopServer.interrupted;
      expect((await device.sync.syncNow()).downloads, isEmpty);
    });

    test('begins at zero if a cursor is too old', () async {
      final device = deviceWith();
      await settleAll();
      shop.oldestCursor = 1000;
      final first = shop.pulls;
      shop.beforePull = () {
        if (shop.pulls == first + 4) throw ShopServer.interrupted;
      };
      final status = await device.sync.syncNow();
      final progress = status.downloads['shop']!;
      expect((progress.records, progress.total), (20, null));
      expect(status.pulledAt, isNotNull, reason: 'the old copy is there');
    });
  });
}
