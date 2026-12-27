/// Records that are shared by every query that contains them.
///
/// ```dart
/// final products = EntityType<Product>(
///   'product',
///   id: (product) => product.id,
///   revision: (product) => product.version,
/// );
///
/// final client = DataClient(config: ClientConfig(entities: EntityStore()));
///
/// final search = DataQuery<List<Product>>(
///   key: QueryKey(['products', 'search', text]),
///   fetcher: (context) => api.search(text),
///   entities: products.list,
/// );
/// ```
library;

export 'package:headwater_core/headwater_core.dart' show EntityShape, LocalEdit;

export 'src/store.dart' show EntityIndex, EntityPart, EntityStore, EntityType;
