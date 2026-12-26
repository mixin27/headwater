/// Connects headwater to Dio.
///
/// ```dart
/// final products = DataQuery<List<Product>>.withInfo(
///   key: QueryKey(['products']),
///   fetcher: (context) =>
///       dio.fetchQuery(context, '/products', decode: parseProducts),
/// );
/// ```
library;

export 'src/dio_requests.dart' show HeadwaterDio, describeDioException;
