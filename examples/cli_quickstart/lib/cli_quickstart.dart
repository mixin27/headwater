import 'package:headwater/headwater.dart';

/// Loads one product list several times and reports what happened to [print].
///
/// The data source is simulated, so this runs without a network.
Future<void> runDemo(void Function(String line) print) async {
  var requests = 0;
  var online = true;

  final client = DataClient();
  final products = DataQuery<List<String>>(
    key: QueryKey([
      'products',
      {'category': 'drinks'},
    ]),
    fetcher: (context) async {
      requests++;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (!online) throw StateError('no connection');
      return ['Coffee', 'Tea', 'Juice'];
    },
    label: 'products',
  );

  final first = await Future.wait([
    for (var i = 0; i < 3; i++) client.fetch(products),
  ]);
  print('Cold load: ${first.length} readers, $requests request');

  await client.fetch(products);
  print('Warm read: still $requests request');

  online = false;
  try {
    await client.refresh(products);
  } on FetchFailure catch (failure) {
    print('Refresh failed: ${failure.message}');
  }
  final snapshot = client.peek(products);
  print('Still showing: ${snapshot.valueOrNull?.join(', ')}');

  await client.close();
  print('Closed: ${client.stats.requests} requests running');
}
