import 'package:drift/drift.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';

import 'shop.dart';

// #region store
final client = DataClient(
  config: ClientConfig(store: DriftCacheStore(database)),
);

final products = DataQuery<List<Product>>(
  key: QueryKey(['products']),
  fetcher: (context) => api.products(),
  codec: JsonValueCodec(
    schema: 'products',
    toJson: (products) => [for (final product in products) product.toJson()],
    fromJson: (json) => [
      for (final item in json! as List<Object?>)
        Product.fromJson(item! as Map<String, Object?>),
    ],
  ),
);
// #endregion

// #region owner
final ownProducts = DataQuery<List<Product>>(
  key: QueryKey(['products']),
  fetcher: (context) => api.products(),
  owner: DriftRecords(
    database,
    updates: TableUpdateQuery.onTable(database.products),
    read: (scope) => database.productsOf(scope.tenant),
    save: (scope, products) => database.saveProducts(scope.tenant, products),
  ),
);
// #endregion

// #region close
Future<void> closeAll() async {
  await client.close();
  await database.close();
}

// #endregion
