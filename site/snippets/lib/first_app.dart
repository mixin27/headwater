// #region app
import 'package:flutter/widgets.dart';
import 'package:headwater_flutter/headwater_flutter.dart';

void main() =>
    runApp(DataClientScope(create: DataClient.new, child: const ProductsApp()));

/// Stands in for a request to your API.
Future<List<String>> loadProducts() async {
  await Future<void>.delayed(const Duration(seconds: 1));
  return ['Tea', 'Coffee', 'Cake'];
}

final products = DataQuery<List<String>>(
  key: QueryKey(['products']),
  fetcher: (context) => loadProducts(),
);

class ProductsApp extends StatelessWidget {
  const ProductsApp({super.key});

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: Center(
      child: QueryBuilder(
        query: products,
        builder: (context, snapshot) {
          if (snapshot.isLoading) return const Text('Loading');
          final names = snapshot.valueOrNull;
          if (names == null) return const Text('Could not load');
          return Text(names.join(', '));
        },
      ),
    ),
  );
}
// #endregion
