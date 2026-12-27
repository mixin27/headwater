import 'dart:async';

import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/headwater_devtools.dart';

/// Prints a report. With `--watch` it goes on until you stop it, so you can
/// look at it in DevTools:
///
///     dart run --observe example/headwater_devtools_example.dart --watch
Future<void> main(List<String> arguments) async {
  final client = DataClient();
  final recorder = DataRecorder(client)..start();
  connectDevTools(client, name: 'example');

  final rates = DataQuery<Map<String, double>>(
    key: QueryKey(['rates']),
    label: 'rates',
    fetcher: (_) => _after(80, {'eur': 0.92}),
  );
  final prices = DataQuery<List<double>>(
    key: QueryKey(['prices']),
    label: 'prices',
    fetcher: (_) async {
      final rate = (await client.fetch(rates))['eur']!;
      return _after(120, [
        for (final price in [5, 7]) price * rate,
      ]);
    },
  );
  final stock = DataQuery<int>(
    key: QueryKey(['stock']),
    label: 'stock',
    policy: const QueryPolicy(retry: RetryPolicy.none()),
    fetcher: (_) => throw const TransportFailure(TransportProblem.offline),
  );

  // Three widgets that need the same data.
  await Future.wait([for (var i = 0; i < 3; i++) client.fetch(prices)]);
  await client.fetch(prices);
  await client.fetch(stock).then((_) {}, onError: (_) {});
  print((await recorder.report()).toText());

  if (arguments.contains('--watch')) {
    print('Open DevTools and look for the headwater_devtools tab.');
    client.watch(prices, pollInterval: const Duration(seconds: 5)).listen(null);
    Timer.periodic(const Duration(seconds: 7), (_) {
      client.invalidate(rates.key);
      client.fetch(stock).ignore();
    });
  } else {
    await client.close();
  }
}

Future<T> _after<T>(int milliseconds, T value) =>
    Future.delayed(Duration(milliseconds: milliseconds), () => value);
