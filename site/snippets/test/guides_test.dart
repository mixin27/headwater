import 'package:flutter_test/flutter_test.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_snippets/first_app.dart' as first_app;
import 'package:headwater_snippets/offline.dart' show products, sell;
import 'package:headwater_snippets/shop.dart';
import 'package:headwater_sync/headwater_sync.dart';
import 'package:headwater_testing/headwater_testing.dart';

void main() {
  // #region stale
  test('loads again after 30 seconds', () async {
    final clock = FakeClock();
    final server = FakeSource<String>();
    final client = DataClient(config: ClientConfig(clock: clock));
    final query = DataQuery(key: QueryKey(['name']), fetcher: server.fetch);

    final first = client.fetch(query);
    await settle(); // let the request start
    await server.succeed(0, 'Tea'); // answer it
    expect(await first, 'Tea');

    clock.advance(const Duration(seconds: 30));
    expect(await client.fetch(query), 'Tea'); // the old value, at once
    await settle();
    expect(server.calls, hasLength(2)); // and a request for a new one

    await client.close();
  });
  // #endregion

  // #region failure
  test('keeps the old value when a refresh fails', () async {
    final server = FakeSource<String>();
    final client = DataClient();
    final query = DataQuery(
      key: QueryKey(['name']),
      policy: const QueryPolicy(retry: RetryPolicy.none()),
      fetcher: server.fetch,
    );
    final first = client.fetch(query);
    await settle();
    await server.succeed(0, 'Tea');
    await first;

    final refresh = client.refresh(query);
    final fails = expectLater(refresh, throwsA(isA<TransportFailure>()));
    await settle();
    await server.fail(1, const TransportFailure(TransportProblem.offline));
    await fails;

    expect(client.peek(query).valueOrNull, 'Tea');
    await client.close();
  });
  // #endregion

  // #region offline
  test('a sale waits until there is a connection', () async {
    var isOnline = false;
    final client = DataClient();
    final sync = SyncEngine(
      client,
      store: MemorySyncStore(),
      backend: SyncBackend(
        send: (entry, context) async => isOnline
            ? const SendAccepted()
            : throw const TransportFailure(TransportProblem.offline),
      ),
      collections: [products],
      operations: [sell],
    );

    await sync.add(sell, const Sale(productId: '7', count: 2));
    await sync.syncNow();
    expect((await sync.status()).unsent, 1);

    isOnline = true;
    await sync.syncNow();
    expect((await sync.status()).unsent, 0);

    await sync.close();
    await client.close();
  });
  // #endregion

  testWidgets('the first app shows its products', (tester) async {
    first_app.main();
    await tester.pump();
    expect(find.text('Loading'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Tea, Coffee, Cake'), findsOneWidget);
    await tester.pumpWidget(const Loading());
    await tester.pump(const Duration(minutes: 10));
  });
}
