/// A data client that shares duplicate requests, serves cached data while it
/// refreshes, and keeps late responses from overwriting newer data.
///
/// ```dart
/// final client = DataClient();
/// final products = DataQuery<List<Product>>(
///   key: QueryKey(['products']),
///   fetcher: (context) => api.products(),
/// );
///
/// final list = await client.fetch(products);
/// final subscription = client.watch(products).listen(render);
/// ```
library;

export 'package:headwater_core/headwater_core.dart';

export 'src/client.dart' show ClientConfig, ClientStats, DataClient, ReadHandle;
export 'src/query.dart' show DataQuery, Fetcher, QueryContext, QueryPolicy;
