import 'package:headwater/headwater.dart';

import 'shop.dart';

final client = DataClient();

// #region mutation
final sell = DataMutation<Sale, Receipt>(
  send: (sale, context) => api.sell(sale, id: context.operationId),
  invalidatesTags: {'products'},
);
// #endregion

Future<void> run(Sale sale) async {
  // #region outcome
  switch (await client.mutate(sell, sale).outcome) {
    case MutationConfirmed(:final value):
      show('Receipt ${value.number}');
    case MutationRejected():
      show('The sale was refused.');
    case MutationUncertain():
      show('We do not know if the sale arrived. Please check.');
    case MutationCancelled():
      break;
  }
  // #endregion
}

final cola = DataQuery<Product>(
  key: QueryKey(['product', 'cola']),
  fetcher: (context) => api.product('cola'),
);

// #region instant
final renameCola = DataMutation<String, Product>(
  send: (name, context) => api.rename('cola', name),
  // Shows at once, and is taken back if the server refuses it.
  edits: (name) => [QueryEdit(cola, (product) => product.copyWith(name: name))],
  // Replaces the edit with what the server saved.
  results: (saved, name) => [QueryEdit(cola, (_) => saved)],
);
// #endregion

// #region failures
Future<Product> loadProduct(String id) async {
  final response = await get('/products/$id');
  return switch (response.status) {
    200 => Product.fromJson(response.json),
    401 => throw const AccessFailure(AccessProblem.unauthenticated),
    >= 500 => throw TransportFailure(
      TransportProblem.server,
      statusCode: response.status,
    ),
    _ => throw RejectedFailure(statusCode: response.status),
  };
}
// #endregion

Future<({int status, Map<String, Object?> json})> get(String path) =>
    throw UnimplementedError();
