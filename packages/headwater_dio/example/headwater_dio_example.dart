import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_dio/headwater_dio.dart';

Future<void> main() async {
  final dio = Dio(
    BaseOptions(
      baseUrl: 'https://api.example.com',
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 8),
    ),
  );
  final client = DataClient();

  final names = DataQuery<List<String>>.withInfo(
    key: QueryKey(['products']),
    fetcher: (context) => dio.fetchQuery(
      context,
      '/products',
      decode: (data) => [
        for (final item in data! as List<dynamic>)
          (item as Map<String, dynamic>)['name'] as String,
      ],
    ),
  );

  try {
    print(await client.fetch(names));
  } on DataFailure catch (failure) {
    // The example host does not exist, so this is what you will see.
    print(failure);
  }

  await client.close();
  dio.close();
}
