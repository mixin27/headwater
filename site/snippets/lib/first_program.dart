// ignore_for_file: avoid_print
// #region program
import 'package:headwater/headwater.dart';

Future<void> main() async {
  final client = DataClient();
  var requests = 0;

  final time = DataQuery<DateTime>(
    key: QueryKey(['time']),
    fetcher: (context) async {
      requests++;
      return DateTime.now();
    },
  );

  // Both ask at the same time, so they share one request.
  await Future.wait([client.fetch(time), client.fetch(time)]);
  // This one comes from the cache.
  await client.fetch(time);
  print('$requests request'); // 1 request

  await client.close();
}

// #endregion
