import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_protocol/headwater_protocol.dart';
import 'package:headwater_sync/headwater_sync.dart';

import 'shop.dart';

// #region model
final products = SyncCollection<Product>(
  name: 'products',
  id: (product) => product.id,
  toJson: (product) => product.toJson(),
  fromJson: Product.fromJson,
);

final sell = SyncOperation<Sale>(
  name: 'sell',
  toJson: (sale) => sale.toJson(),
  fromJson: Sale.fromJson,
  inOrder: false, // sales can be sent in any order
  changes: (sale) => [
    products.patch(
      sale.productId,
      (product) => product.copyWith(stock: product.stock - sale.count),
    ),
  ],
);
// #endregion

// #region engine
final server = HeadwaterServer(
  Dio(),
  'https://example.com/sync',
  headers: (scope) async => {
    'authorization': 'Bearer ${await auth.tokenOf(scope.principal)}',
  },
);

final client = DataClient(scope: const DataScope(principal: 'anna'));

final sync = SyncEngine(
  client,
  store: DriftSyncStore(database),
  backend: server.backend,
  collections: [products],
  operations: [sell],
  feeds: const [
    SyncFeed('shop', collections: {'products'}),
  ],
);
// #endregion

Future<void> use() async {
  // #region use
  try {
    // Completes when the sale is safe on the device.
    await sync.add(sell, const Sale(productId: '7', count: 2));
    show('Sold');
  } on StorageFailure {
    show('Not sold. The device could not save it.');
  }
  // #endregion

  // #region watch
  sync.watchAll(products).listen((records) {
    for (final record in records) {
      show('${record.value.name}: ${record.value.stock}');
    }
  });

  sync.watchStatus().listen((status) {
    show('${status.unsent} waiting, ${status.needsAttention} need you');
  });
  // #endregion

  // #region outbox
  final open = await sync.outbox(
    statuses: {
      OutboxStatus.rejected,
      OutboxStatus.conflict,
      OutboxStatus.uncertain,
    },
  );
  for (final entry in open) {
    switch (entry.status) {
      case OutboxStatus.rejected: // the server refused it
        await sync.discard(entry.id);
      case OutboxStatus.conflict: // someone else changed the record
        await sync.resolve(entry.id, keepMine: false);
      case OutboxStatus.uncertain: // look it up, then say what you found
        await sync.settle(entry.id, applied: true);
      default:
        break;
    }
  }
  // #endregion

  // #region hints
  final hints = server.follow(sync);
  // #endregion
  show(hints);
}

// #region edits
final productEdits = RecordEdits(products, onConflict: OnConflict.mergeFields);

Future<void> changePrice(String id, int price) =>
    sync.edit(productEdits, id, (product) => product.copyWith(price: price));
// #endregion
