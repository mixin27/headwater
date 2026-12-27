import 'package:flutter_test/flutter_test.dart';
import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:market/main.dart';
import 'package:market/market_screen.dart';
import 'package:market/market_server.dart';
import 'package:material_ui/material_ui.dart';

/// Scrolls through live prices while messages get lost, the connection breaks
/// and the server fails. Returns numbers to report.
Future<String> runScenario(WidgetTester tester) async {
  final server = MarketServer()..rate = 1000;
  await tester.pumpWidget(MarketApp(server: server));
  final market = tester.state<MarketAppState>(find.byType(MarketApp)).market;

  Future<void> run(int milliseconds) async {
    for (var i = 0; i < milliseconds; i += 20) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> until(LiveStatus status) async {
    for (var i = 0; i < 1000; i++) {
      if (market.live.peek(market.prices).status == status &&
          market.live.peek(market.volume).status == status) {
        return;
      }
      await tester.pump(const Duration(milliseconds: 20));
    }
    fail(
      'never $status: ${market.live.peek(market.prices)}, '
      '${market.live.peek(market.volume)}',
    );
  }

  /// Stops trading for a moment and compares everything with the server.
  Future<void> expectCorrect() async {
    final rate = server.rate;
    final loss = server.loss;
    server
      ..loss = 0
      ..rate = 50;
    await run(200);
    await until(LiveStatus.live);
    server.rate = 0;
    await run(300);
    await until(LiveStatus.live);
    expect(market.live.peek(market.prices).valueOrNull, server.prices);
    expect(market.live.peek(market.volume).valueOrNull, server.volume);
    server
      ..rate = rate
      ..loss = loss;
  }

  await until(LiveStatus.live);
  expect(find.text('Live'), findsOneWidget);
  await run(1000);
  await expectCorrect();

  // Lose messages while the list moves.
  server.loss = 0.002;
  final seen = <LiveStatus>{};
  final list = find.byType(Scrollable).last;
  for (var i = 0; i < 10; i++) {
    await tester.fling(list, Offset(0, i < 7 ? -300 : 300), 1500);
    for (var j = 0; j < 15; j++) {
      await run(20);
      seen.add(market.live.peek(market.prices).status);
    }
  }
  expect(server.lost, greaterThan(0));
  expect(seen, containsAll([LiveStatus.live, LiveStatus.recovering]));
  await expectCorrect();

  // The list keeps its place while prices change. Its order may not.
  await run(3000);
  final rows = tester.widgetList<StockRow>(find.byType(StockRow));
  final first = rows.first.id;
  final offset = tester.state<ScrollableState>(list).position.pixels;
  expect(offset, greaterThan(0));
  server.loss = 0;
  await run(2500);
  expect(tester.state<ScrollableState>(list).position.pixels, offset);
  expect(tester.widgetList<StockRow>(find.byType(StockRow)).first.id, first);

  // Break the connection. Old prices stay until the new ones are complete.
  await tester.tap(find.text('Break connection'));
  await until(LiveStatus.connecting);
  await run(100);
  expect(find.text('Connecting'), findsOneWidget);
  expect(market.live.peek(market.prices).hasValue, isTrue);
  await until(LiveStatus.live);
  await expectCorrect();

  // The server cannot answer. The app says so instead of pretending.
  server
    ..answers = false
    ..loss = 0.02;
  await until(LiveStatus.degraded);
  await run(100);
  expect(find.text('Prices may be wrong'), findsOneWidget);
  server
    ..answers = true
    ..loss = 0;
  market.client.revalidate(spread: Duration.zero);
  await until(LiveStatus.live);
  await expectCorrect();

  final prices = market.live.stats[market.prices.key]!;
  final volume = market.live.stats[market.volume.key]!;
  expect(prices.maxWaitingEvents, lessThanOrEqualTo(4097));
  expect(volume.maxWaitingEvents, lessThanOrEqualTo(4097));
  // Only trades can pile up, while the server does not answer.
  expect(prices.overflows, 0);

  await tester.pumpWidget(const SizedBox());
  await run(200);
  expect(market.live.stats, isEmpty);
  return 'prices: $prices\nvolume: $volume\nlost: ${server.lost}';
}
