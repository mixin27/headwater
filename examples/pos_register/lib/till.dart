import 'package:drift/drift.dart' show QueryExecutor;
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:headwater_sync/headwater_sync.dart';

import 'shop.dart';
import 'shop_server.dart';

/// A till with its own database.
class Till {
  Till({
    required QueryExecutor file,
    required ShopServer server,
    required bool Function() isConnected,
  }) : _database = HeadwaterDatabase(file) {
    sync = SyncEngine(
      client,
      store: DriftSyncStore(_database),
      backend: server.backend(isConnected),
      collections: [products],
      operations: [sell, pay, edits.operation],
      feeds: const [
        SyncFeed('shop', collections: {'products'}),
      ],
      // An app with many users would wait longer, or use a live connection.
      policy: const SyncPolicy(pullInterval: Duration(seconds: 2)),
    );
  }

  final HeadwaterDatabase _database;
  final DataClient client = DataClient();
  late final SyncEngine sync;

  late final DataQuery<List<SyncRecord<Product>>> catalog = sync.query(
    products,
  );

  /// Saves a sale. When this completes, the customer can go.
  Future<void> charge(Map<Product, int> cart) => sync.addGroup([
    for (final MapEntry(key: product, value: count) in cart.entries)
      sell(SaleLine(product: product.id, count: count)),
    pay(total(cart)),
  ]);

  static int total(Map<Product, int> cart) =>
      cart.entries.fold(0, (sum, line) => sum + line.key.price * line.value);

  Future<void> setPrice(Product product, int price) =>
      sync.edit(edits, product.id, (now) => now.copyWith(price: price));

  /// Stops in the middle of whatever it does, as if the power went out.
  Future<void> crash() async {
    await client.close();
    // The operating system would free the file of a process that ended. This one
    // goes on, so let a running transaction end.
    await _database.transaction(() async {});
    await _database.close();
  }

  Future<void> close() async {
    await sync.close();
    await crash();
  }
}
