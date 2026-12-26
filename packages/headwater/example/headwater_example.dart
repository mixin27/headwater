import 'package:headwater/headwater.dart';

Future<void> main() async {
  final client = DataClient();
  var requests = 0;

  final greeting = DataQuery<String>(
    key: QueryKey(['greeting']),
    fetcher: (context) async {
      requests++;
      return 'Hello';
    },
  );

  // Two readers share one request.
  final results = await Future.wait([
    client.fetch(greeting),
    client.fetch(greeting),
  ]);
  print('$results from $requests request');

  // Later reads use the cached value while it is fresh.
  await client.fetch(greeting);
  print('Still $requests request');

  await client.close();
}
