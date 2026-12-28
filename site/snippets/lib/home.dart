import 'package:flutter/widgets.dart';
import 'package:headwater_flutter/headwater_flutter.dart';

import 'shop.dart';

// #region home
final products = DataQuery<List<Product>>(
  key: QueryKey(['products']),
  fetcher: (context) => api.products(),
);

Widget build(BuildContext context) => QueryBuilder(
  query: products,
  builder: (context, snapshot) => snapshot.isLoading
      ? const Loading()
      : ProductList(snapshot.valueOrNull ?? const []),
);
// #endregion

class ProductList extends StatelessWidget {
  const ProductList(this.products, {super.key});

  final List<Product> products;

  @override
  Widget build(BuildContext context) =>
      Column(children: [for (final product in products) ProductRow(product)]);
}
