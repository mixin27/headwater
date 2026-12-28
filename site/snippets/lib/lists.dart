import 'package:flutter/widgets.dart';
import 'package:headwater_entities/headwater_entities.dart';
import 'package:headwater_flutter/headwater_flutter.dart';

import 'shop.dart';

// #region query
InfiniteDataQuery<Product, String> found(String text) => InfiniteDataQuery(
  key: QueryKey(['search', text]),
  fetchPage: (context, cursor) async {
    final page = await api.search(text, after: cursor);
    return DataPage(items: page.products, next: page.nextCursor);
  },
  idOf: (product) => product.id,
);
// #endregion

// #region widget
class SearchResults extends StatelessWidget {
  const SearchResults({required this.text, super.key});

  final String text;

  static Widget _buildRow(BuildContext context, Product product) =>
      ProductRow(product);

  @override
  Widget build(BuildContext context) => PagedBuilder(
    query: found(text),
    builder: (context, snapshot, pager) {
      if (snapshot.isLoading) return const Loading();
      if (!snapshot.hasValue) return TryAgain(onTap: pager.loadNext);
      return PagedListView(
        pager: pager,
        snapshot: snapshot,
        itemBuilder: _buildRow,
      );
    },
  );
}
// #endregion

// #region entities
final products = EntityType<Product>(
  'product',
  id: (product) => product.id,
  revision: (product) => product.version,
);

final client = DataClient(config: ClientConfig(entities: EntityStore()));

final drinks = DataQuery<List<Product>>(
  key: QueryKey(['products', 'drinks']),
  fetcher: (context) => api.products(category: 'drinks'),
  entities: products.list,
);

final cola = DataQuery<Product>(
  key: QueryKey(['product', 'cola']),
  fetcher: (context) => api.product('cola'),
  entities: products.one,
);
// #endregion

// #region rename
final rename = DataMutation<({String id, String name}), Product>(
  send: (input, context) => api.rename(input.id, input.name),
  edits: (input) => [
    products.patch(input.id, (product) => product.copyWith(name: input.name)),
  ],
  results: (saved, input) => [products.put(saved)],
);
// #endregion
