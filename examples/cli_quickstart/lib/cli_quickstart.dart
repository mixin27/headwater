import 'package:headwater/headwater.dart';

/// A small shop API that runs in memory and can be told to misbehave.
final class FakeShop {
  /// How many units are left.
  int stock = 10;

  /// How many requests arrived.
  int requests = 0;

  /// How many of the next requests fail for a moment.
  int failures = 0;

  /// Whether the shop can be reached at all.
  bool online = true;

  Future<void> _arrive() async {
    requests++;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (!online) throw const TransportFailure(TransportProblem.offline);
    if (failures > 0) {
      failures--;
      throw const TransportFailure(TransportProblem.server, statusCode: 503);
    }
  }

  /// Returns the stock.
  Future<int> readStock() async {
    await _arrive();
    return stock;
  }

  /// Sells [quantity] units and returns what is left.
  Future<int> sell(int quantity) async {
    await _arrive();
    return stock -= quantity;
  }
}

/// Reads and changes the stock of a [FakeShop], and reports each step to
/// [print].
Future<void> runDemo(void Function(String line) print) async {
  final shop = FakeShop();
  final client = DataClient();

  final stock = DataQuery<int>(
    key: QueryKey(['stock', 'coffee']),
    fetcher: (context) => shop.readStock(),
    policy: const QueryPolicy(
      retry: RetryPolicy(baseDelay: Duration(milliseconds: 20)),
    ),
    tags: const {'stock'},
    label: 'stock',
  );
  final sell = DataMutation<int, int>(
    send: (quantity, context) => shop.sell(quantity),
    invalidatesTags: const {'stock'},
    label: 'sell',
  );

  final first = await Future.wait([
    for (var i = 0; i < 3; i++) client.fetch(stock),
  ]);
  print('Shared: ${first.length} readers, ${shop.requests} request');

  await client.fetch(stock);
  print('Cached: still ${shop.requests} request');

  shop.failures = 1;
  await client.refresh(stock);
  print('Retried: ${shop.requests - 1} tries for one refresh');

  final unwanted = client.start(stock, mode: ReadMode.networkOnly)..cancel();
  await unwanted.result.then<void>(
    (_) {},
    onError: (Object failure) => print('Cancelled: $failure'),
  );

  final outcome = await client.mutate(sell, 2).outcome;
  print(switch (outcome) {
    MutationConfirmed(:final value) => 'Sold 2: $value left',
    MutationRejected(:final failure) => 'Not sold: $failure',
    MutationUncertain() => 'Unknown: check before selling again',
    MutationCancelled() => 'Cancelled',
  });

  // The sale made the cached stock out of date. It is shown while it reloads.
  final old = await client.fetch(stock);
  final updated = await client.refresh(stock);
  print('Refreshed: $old, then $updated');

  shop.online = false;
  try {
    await client.refresh(stock);
  } on TransportFailure catch (failure) {
    print('Offline: ${failure.message}');
  }
  print('Still showing: ${client.peek(stock).valueOrNull}');

  await client.close();
}
