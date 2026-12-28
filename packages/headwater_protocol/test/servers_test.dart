@TestOn('vm')
@Tags(['servers'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_protocol/headwater_protocol.dart';
import 'package:headwater_sync/headwater_sync.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

import 'support/shop.dart';

final hasDatabase = Platform.environment.containsKey('HEADWATER_TEST_DATABASE');

/// A server of the shop, as a process.
final class ShopServer {
  ShopServer._(this._process, this.port, this._database);

  /// Starts the server that is tested now.
  static late List<String> command;

  static Future<ShopServer> start({String? database, int port = 0}) async {
    final process = await Process.start(command.first, [
      ...command.skip(1),
      database ?? '',
      '$port',
    ]);
    final errors = process.stderr.transform(utf8.decoder).join();
    final line = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .onError((_, _) async => throw StateError(await errors));
    final server = ShopServer._(process, int.parse(line), database);
    addTearDown(() async {
      server._process.kill(ProcessSignal.sigkill);
      // Windows does not delete a program that still runs.
      await server._process.exitCode;
    });
    return server;
  }

  Process _process;
  final int port;
  final String? _database;
  final HttpClient _http = HttpClient();

  /// Ends the process without a warning, and starts another in its place.
  Future<void> crash([Duration downtime = Duration.zero]) async {
    _process.kill(ProcessSignal.sigkill);
    await _process.exitCode;
    await Future<void>.delayed(downtime);
    _process = (await start(database: _database, port: port))._process;
  }

  Future<String> control(Json action) async {
    final request = await _http.post('127.0.0.1', port, '/control');
    request.write(jsonEncode(action));
    return utf8.decodeStream(await request.close());
  }

  Future<void> put(String id, int stock, {int price = 100}) => control({
    'do': 'put',
    'record': {
      'collection': 'products',
      'id': id,
      'value': {
        'id': id,
        'name': 'Tea',
        'price': price,
        'stock': stock,
        'cost': 60,
      },
    },
  });
}

final class Till {
  Till(ShopServer server, String user, {bool follows = false})
    : client = DataClient(scope: DataScope(principal: user)) {
    this.server = HeadwaterServer(
      _dio,
      'http://127.0.0.1:${server.port}/sync',
      headers: (scope) => {'authorization': 'Bearer ${scope.principal}'},
      pageSize: 7,
    );
    sync = SyncEngine(
      client,
      store: MemorySyncStore(),
      backend: this.server.backend,
      collections: [products, sales],
      operations: operations,
      feeds: feeds,
      policy: const SyncPolicy(
        baseDelay: Duration(milliseconds: 5),
        maxDelay: Duration(milliseconds: 50),
        pullInterval: null,
      ),
    );
    if (follows) hints = this.server.follow(sync);
    addTearDown(close);
  }

  final Dio _dio = Dio();
  final DataClient client;
  late final HeadwaterServer server;
  late final SyncEngine sync;
  ServerHints? hints;

  Future<void> close() async {
    hints?.close();
    await sync.close();
    await client.close();
    _dio.close(force: true);
  }

  /// Goes on until everything is sent and read. Later edits wait for a conflict,
  /// so it settles them.
  Future<void> finish() async {
    for (var i = 0; ; i++) {
      final status = await sync.syncNow();
      final conflicts = await sync.outbox(statuses: {OutboxStatus.conflict});
      if (status.unsent == 0 && conflicts.isEmpty) break;
      for (final conflict in conflicts) {
        await sync.resolve(conflict.id, keepMine: false);
      }
      if (i > 1000) fail('It does not end: ${(await sync.status()).counts}');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    // What another till did meanwhile.
    while ((await sync.syncNow()).failure != null) {}
  }

  Future<Map<String, Json>> all(SyncCollection<Json> collection) async => {
    for (final record in await sync.readAll(collection))
      record.id: record.value,
  };

  Future<OutboxEntry> entry(String id) async =>
      (await sync.outbox()).firstWhere((entry) => entry.id == id);
}

Future<void> until(FutureOr<bool> Function() condition) async {
  final watch = Stopwatch()..start();
  while (!await condition()) {
    if (watch.elapsed > const Duration(seconds: 15)) fail('It took too long.');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('Node.js:', () {
    setUpAll(
      () => ShopServer.command = [
        'node',
        '../../server/node/test/support/shop_server.ts',
      ],
    );
    _tests();
  });
  group('Dart:', () {
    setUpAll(() async {
      // It starts faster than from source, which matters when it crashes.
      final work = await Directory.systemTemp.createTemp('headwater_shop');
      addTearDown(() => work.delete(recursive: true));
      final program = '${work.path}/shop_server.exe';
      final result = await Process.run(Platform.resolvedExecutable, [
        'compile',
        'exe',
        '../headwater_server/test/support/shop_server.dart',
        '--output',
        program,
      ]);
      if (result.exitCode != 0) fail('${result.stdout}${result.stderr}');
      ShopServer.command = [program];
    });
    _tests();
  });
}

void _tests() {
  for (final seed in [1, 2, 3, 4, 5]) {
    test('two tills on a poor connection end up with the same shop, $seed', () {
      return _sellOnPoorConnection(seed);
    });
  }

  test('a server that crashes while tills sell takes each sale once', () async {
    // Not `skip`, because `--run-skipped` would run it all the same.
    if (!hasDatabase) return markTestSkipped('No database');
    final server = await ShopServer.start(
      database:
          'headwater_crash_${pid}_${DateTime.now().millisecondsSinceEpoch}',
    );
    await server.put('1', 100000);
    final tills = [Till(server, 'anna'), Till(server, 'ben')];
    var isOpen = true;
    var made = 0;
    final selling = [
      for (final (i, till) in tills.indexed)
        () async {
          for (var j = 0; isOpen; j++) {
            await till.sync.add(sell, sale('s-$i-$j', '1'), id: 's-$i-$j');
            made++;
            await Future<void>.delayed(const Duration(milliseconds: 2));
          }
        }(),
    ];
    final random = Random(3);
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(
        Duration(milliseconds: 100 + random.nextInt(200)),
      );
      await server.crash();
    }
    isOpen = false;
    await Future.wait(selling);
    for (final till in tills) {
      await till.finish();
    }
    for (final till in tills) {
      await till.finish();
      expect(await till.all(sales), hasLength(made));
      expect((await till.all(products))['1']!['stock'], 100000 - made);
      expect((await till.sync.outbox()).map((entry) => entry.status).toSet(), {
        OutboxStatus.confirmed,
      });
    }
    expect(made, greaterThan(200));
    await server.control({'do': 'close'});
  });

  test(
    'a till that was away too long reads again and keeps its sales',
    () async {
      final server = await ShopServer.start();
      await server.put('1', 10);
      await server.put('2', 10);
      final till = Till(server, 'anna');
      await till.finish();
      await server.control({
        'do': 'remove',
        'record': {'collection': 'products', 'id': '2'},
      });
      await server.put('1', 8);
      await server.control({'do': 'forget'});
      await till.sync.add(sell, sale('s-1', '1'), id: 's-1');
      await till.finish();
      expect((await till.all(products)).keys, ['1']);
      expect((await till.all(products))['1']!['stock'], 7);
      expect((await till.entry('s-1')).status, OutboxStatus.confirmed);
    },
  );

  test(
    'a user who loses access keeps what was done, and does no more',
    () async {
      final server = await ShopServer.start();
      await server.put('1', 10);
      final till = Till(server, 'ben');
      await till.finish();
      expect((await till.all(products))['1'], isNot(contains('cost')));
      // The answer is lost, and then the access.
      await server.control({'do': 'disturb', 'lose': 1});
      await till.sync.add(sell, sale('s-1', '1'), id: 's-1');
      await until(() async => (await till.entry('s-1')).attempts > 1);
      await server.control({'do': 'revoke', 'user': 'ben'});
      await server.control({'do': 'disturb'});
      await till.sync.add(sell, sale('s-2', '1'), id: 's-2');
      await until(() async {
        till.sync.syncNow().ignore();
        return (await till.entry('s-2')).status == OutboxStatus.rejected;
      });
      expect((await till.entry('s-1')).status, OutboxStatus.confirmed);
      expect((await till.entry('s-2')).failureCode, 'forbidden');
      // The write is refused before the next read is.
      expect((await till.sync.syncNow()).failure, isA<AccessFailure>());
    },
  );

  test(
    'a new product gets its ID from the server, also in later sales',
    () async {
      final server = await ShopServer.start();
      final till = Till(server, 'anna');
      await till.finish();
      final juice = {'id': 'new-1', 'name': 'Juice', 'price': 3, 'stock': 5};
      final create = productEdits.create(juice);
      await till.sync.add(create.operation, create.input, id: 'c-1');
      await till.sync.edit(productEdits, 'new-1', (p) => {...p, 'price': 4});
      await till.finish();
      final MapEntry(:key, :value) = (await till.all(products)).entries.single;
      expect(key, isNot('new-1'));
      expect(value, {'id': key, 'name': 'Juice', 'price': 4, 'stock': 5});
    },
  );

  test('a change on one till shows on another at once', () async {
    final server = await ShopServer.start();
    await server.put('1', 10);
    final one = Till(server, 'anna');
    final two = Till(server, 'ben', follows: true);
    await until(() => two.hints!.isConnected);
    await one.sync.add(sell, sale('s-1', '1'), id: 's-1');
    await until(() async => (await two.all(products))['1']?['stock'] == 9);
  });

  test('many tills connect again after a restart, not all at once', () async {
    final server = await ShopServer.start();
    await server.put('1', 10);
    final tills = [
      for (var i = 0; i < 100; i++) Till(server, 'anna', follows: true),
    ];
    Future<int> streams() async =>
        int.parse(await server.control({'do': 'streams'}));
    await until(() async => await streams() == 100);
    final watch = Stopwatch()..start();
    await server.crash();
    int? half;
    await until(() async {
      final count = await streams();
      if (count >= 50) half ??= watch.elapsedMilliseconds;
      return count == 100;
    });
    // They choose a time in the first five seconds.
    expect(half, greaterThan(1000));
    await until(() => tills.every((till) => till.hints!.isConnected));
  });

  test('the server says what it offers', () async {
    final server = await ShopServer.start();
    final offer = await Till(
      server,
      'anna',
    ).server.capabilities(scope: const DataScope(principal: 'anna'));
    expect(offer.receiptDays, greaterThanOrEqualTo(30));
    expect(offer.feeds, {'shop'});
    expect(offer.operations.keys, containsAll(['sell', 'pay']));
  });
}

Future<void> _sellOnPoorConnection(int seed) async {
  final server = await ShopServer.start();
  await server.put('1', 1000);
  await server.put('2', 5);
  await server.control({'do': 'disturb', 'lose': 0.25, 'drop': 0.25});
  final random = Random(seed);
  final tills = [Till(server, 'anna'), Till(server, 'anna')];
  var made = 0;
  for (var i = 0; i < 60; i++) {
    final till = tills[random.nextInt(2)];
    final id = 's-$i';
    switch (random.nextInt(6)) {
      case 0:
        await till.sync.addGroup([
          sell(sale(id, '1')),
          pay({'sale': id, 'amount': random.nextInt(3)}),
        ], id: id);
        made++;
      case 1:
        if (await till.sync.read(products, '2') != null) {
          await till.sync.edit(
            productEdits,
            '2',
            (product) => {...product, 'price': i},
          );
        }
      case 2:
        await server.put('3', i);
      case 3:
        await server.control({'do': 'forget'});
      default:
        final product = random.nextInt(4) == 0 ? '2' : '1';
        await till.sync.add(sell, sale(id, product), id: id);
        made++;
    }
    if (random.nextInt(3) == 0) till.sync.syncNow().ignore();
  }
  await server.control({'do': 'disturb'});
  for (final till in [...tills, ...tills]) {
    await till.finish();
  }
  final [one, two] = tills;
  expect(await one.all(products), await two.all(products));
  expect(await one.all(sales), await two.all(sales));
  final entries = [...await one.sync.outbox(), ...await two.sync.outbox()];
  final sold = entries.where((entry) => entry.id.startsWith('s-')).toList();
  expect(sold, hasLength(made));
  final confirmed = {
    for (final entry in sold)
      if (entry.status == OutboxStatus.confirmed) entry.id,
  };
  expect(
    sold.where((entry) => !confirmed.contains(entry.id)),
    everyElement(
      isA<OutboxEntry>().having(
        (entry) => entry.status,
        'status',
        OutboxStatus.rejected,
      ),
    ),
  );
  // Each accepted sale counts once.
  final all = await one.all(sales);
  expect(all.keys.toSet(), confirmed);
  final fromFirst = all.values.where((sale) => sale['product'] == '1');
  expect((await one.all(products))['1']!['stock'], 1000 - fromFirst.length);
  expect(fromFirst, isNotEmpty);
}
