import 'package:drift/drift.dart' show QueryExecutor, TableUpdateQuery;
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_flutter/headwater_flutter.dart';

import 'database.dart';
import 'shop_api.dart';

/// Everything the app needs to show a catalog. Widgets do not see the database
/// or the server.
class Catalog {
  Catalog(QueryExecutor executor, this.api, {String shop = '7'})
    : database = AppDatabase(executor) {
    client = DataClient(
      scope: DataScope(tenant: shop),
      config: ClientConfig(store: DriftCacheStore(database)),
    );
  }

  final AppDatabase database;
  final ShopApi api;
  late final DataClient client;

  /// Kept in the app's own table, with the favorites the app adds.
  late final DataQuery<List<Product>> products = DataQuery(
    key: QueryKey(['products']),
    fetcher: (context) => api.products(context.scope.tenant),
    owner: DriftRecords(
      database,
      updates: TableUpdateQuery.onTable(database.products),
      read: (scope) async {
        final products = await database.productsOf(scope.tenant);
        return products.isEmpty ? null : products;
      },
      save: (scope, products) => database.saveProducts(scope.tenant, products),
    ),
    label: 'products',
  );

  /// Kept as a copy in headwater's table.
  late final DataQuery<String> openingHours = DataQuery(
    key: QueryKey(['openingHours']),
    fetcher: (context) => api.openingHours(context.scope.tenant),
    codec: JsonValueCodec(
      schema: 'openingHours',
      toJson: (text) => text,
      fromJson: (json) => json! as String,
    ),
    label: 'openingHours',
  );

  /// Moves to another shop and removes everything saved for this one.
  Future<void> changeShop(String shop) async {
    final old = client.scope.tenant;
    await client.changeScope(DataScope(tenant: shop));
    await database.deleteShop(old);
  }

  Future<void> close() async {
    await client.close();
    await database.close();
  }
}
