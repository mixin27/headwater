import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late ShopServer server;
  setUp(() => server = ShopServer()..put(const Product('a', stock: 10)));

  test('the events of one write belong together, and say why', () async {
    final device = Device(server);
    await settleAll();
    server.beforeSend = () => throw ShopServer.offline;
    await device.sync.add(sell, const Sale('s1', 'a', 1));
    await device.sync.add(sell, const Sale('s2', 'a', 1));
    await settleAll();
    server.beforeSend = null;
    device.client.revalidate();
    await device.advance(const Duration(minutes: 3));
    expect((await device.sync.status()).isDone, isTrue);

    final traces = <int, List<DataEvent>>{};
    for (final event in device.observer.events) {
      final trace = event.trace;
      if (trace != null && event.kind.name.startsWith('sync')) {
        (traces[trace] ??= []).add(event);
      }
    }
    expect(traces, hasLength(2));
    for (final events in traces.values) {
      expect(events.first.kind, DataEventKind.syncQueued);
      expect(events.last.kind, DataEventKind.syncConfirmed);
      expect(events.every((event) => event.label == 'sell'), isTrue);
    }
    expect(
      device.observer.events
          .where((event) => event.kind == DataEventKind.syncRetryScheduled)
          .map((event) => event.reason),
      everyElement('offline'),
    );
    expect(device.observer.count(DataEventKind.syncRetryScheduled), isPositive);
  });

  test('inspect shows how much waits and what needs a decision', () async {
    final device = Device(server);
    await settleAll();
    server.beforeSend = () => throw const RejectedFailure(code: 'sold_out');
    await device.sync.add(sell, const Sale('s1', 'a', 1));
    await settleAll();
    server.beforeSend = () => throw ShopServer.offline;
    await device.sync.add(sell, const Sale('s2', 'a', 1));
    await settleAll();
    device.clock.advance(const Duration(milliseconds: 500));

    final part = await device.sync.inspect();
    expect(part.name, 'sync');
    expect(part.facts['waiting'], 1);
    expect(part.facts['rejected'], 1);
    expect(part.facts['problem'], 'offline');
    expect(part.facts['oldestWaitingMs'], 500);
    expect(part.items, [
      {'label': 'sell', 'status': 'rejected', 'attempts': 1, 'ageMs': 500},
    ]);
  });
}
