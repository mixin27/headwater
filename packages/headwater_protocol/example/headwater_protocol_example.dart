import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_protocol/headwater_protocol.dart';
import 'package:headwater_sync/headwater_sync.dart';
import 'package:headwater_testing/headwater_testing.dart';

/// Sells tea in the example shop of a server.
///
/// Start the server first: `dart run example/shop.dart` in
/// `packages/headwater_server`, or `npm run example` in `server/node`.
Future<void> main() async {
  final products = SyncCollection<Map<String, Object?>>(
    name: 'products',
    id: (product) => product['id']! as String,
    toJson: (product) => product,
    fromJson: (json) => json,
  );
  final sell = SyncOperation<Map<String, Object?>>(
    name: 'sell',
    toJson: (sale) => sale,
    fromJson: (json) => json,
    inOrder: false,
    changes: (sale) => [
      products.patch(
        sale['product']! as String,
        (product) => {
          ...product,
          'stock': (product['stock']! as int) - (sale['count']! as int),
        },
      ),
    ],
  );

  final dio = Dio();
  final server = HeadwaterServer(
    dio,
    'http://localhost:8080/sync',
    headers: (scope) => {'authorization': 'Bearer ${scope.principal}'},
  );
  final client = DataClient(scope: const DataScope(principal: 'anna'));
  final sync = SyncEngine(
    client,
    // An app uses DriftSyncStore, which keeps the writes on disk.
    store: MemorySyncStore(),
    backend: server.backend,
    collections: [products],
    operations: [sell],
    feeds: const [
      SyncFeed('shop', collections: {'products'}),
    ],
  );
  final hints = server.follow(sync);

  final status = await sync.syncNow();
  if (status.failure != null) print('No answer: ${status.failure}');
  for (final MapEntry(key: id, value: product) in {
    for (final record in await sync.readAll(products)) record.id: record.value,
  }.entries) {
    print('$id: ${product['name']}, ${product['stock']} left');
  }

  await sync.add(sell, {'product': '1', 'count': 2});
  await sync.syncNow();
  for (final entry in await sync.outbox()) {
    print('${entry.operations.single.name}: ${entry.status.name}');
  }
  print('Now ${(await sync.read(products, '1'))?.value['stock']} left');

  hints.close();
  await sync.close();
  await client.close();
  dio.close();
}
