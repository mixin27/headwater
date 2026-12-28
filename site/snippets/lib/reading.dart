import 'package:dio/dio.dart';
import 'package:headwater_dio/headwater_dio.dart';
import 'package:headwater_flutter/headwater_flutter.dart';

import 'shop.dart';

final client = DataClient();

// #region query
DataQuery<List<Product>> productsIn(String category) => DataQuery(
  key: QueryKey(['products', category]),
  fetcher: (context) => api.products(category: category),
  tags: {'products'},
);
// #endregion

Future<void> read() async {
  // #region read
  final drinks = await client.fetch(productsIn('drinks'));

  final subscription = client.watch(productsIn('drinks')).listen((snapshot) {
    show(snapshot.valueOrNull);
  });
  // #endregion
  show(drinks);
  await subscription.cancel();
}

// #region policy
final settings = DataQuery<List<Product>>(
  key: QueryKey(['menu']),
  fetcher: (context) => api.products(),
  policy: const QueryPolicy(
    staleTime: Duration(minutes: 10), // fresh for 10 minutes
    maxAge: Duration(days: 1), // never shown when older
  ),
);
// #endregion

Future<void> current() async {
  // #region current
  // Everything with this tag loads again: now if it is on screen, else later.
  client.invalidateTags({'products'});

  // Wait for a value from the server.
  final now = await client.refresh(productsIn('drinks'));

  // Ask again every 10 seconds while someone listens.
  final polled = client.watch(
    productsIn('drinks'),
    pollInterval: const Duration(seconds: 10),
  );
  // #endregion
  show([now, polled]);
}

// #region dio
final dio = Dio(BaseOptions(baseUrl: 'https://api.example.com'));

final products = DataQuery<List<Product>>.withInfo(
  key: QueryKey(['products']),
  fetcher: (context) => dio.fetchQuery(
    context,
    '/products',
    decode: (json) => [
      for (final item in json! as List<Object?>)
        Product.fromJson(item! as Map<String, Object?>),
    ],
  ),
);
// #endregion
