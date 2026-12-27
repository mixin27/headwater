import 'package:drift/drift.dart' show QueryExecutor;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:offline_catalog/main.dart';
import 'package:offline_catalog/shop_api.dart';

/// Loads, marks a favorite, loses the connection, restarts, reconnects and
/// changes shop. [open] must return the same database each time.
Future<void> runScenario(
  WidgetTester tester,
  QueryExecutor Function() open,
) async {
  final api = ShopApi(delay: const Duration(milliseconds: 50));

  // The database works in real time, which a widget test does not wait for.
  Future<void> until(Finder finder) async {
    for (var i = 0; i < 300; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (finder.evaluate().isNotEmpty) return;
    }
    expect(finder, findsWidgets);
  }

  await tester.pumpWidget(CatalogApp(api: api, open: open));
  await until(find.text('Up to date'));
  await until(find.text('Shop 7 is open 08:00 to 20:00'));
  expect(find.text('Coffee'), findsOneWidget);
  expect(find.text('1510 Ks'), findsOneWidget);

  await tester.tap(find.byTooltip('Add favorite').first);
  await until(find.byIcon(Icons.star));
  expect(api.loads, 1, reason: 'a local change needs no request');

  await tester.tap(find.byType(Switch));
  await tester.pump();
  await tester.tap(find.byTooltip('Restart'));
  await until(find.text('No connection. Showing saved products'));
  expect(find.text('1510 Ks'), findsOneWidget);
  expect(find.byIcon(Icons.star), findsOneWidget);
  expect(find.text('Shop 7 is open 08:00 to 20:00'), findsOneWidget);

  await tester.tap(find.byType(Switch));
  await until(find.text('1520 Ks'));
  expect(find.byIcon(Icons.star), findsOneWidget, reason: 'kept by the save');

  await tester.tap(find.byType(Switch));
  await tester.pump();
  await tester.tap(find.byTooltip('Change shop'));
  await until(find.text('No connection and nothing saved'));
  expect(find.text('Coffee'), findsNothing);
  await tester.tap(find.byTooltip('Restart'));
  await until(find.text('No connection and nothing saved'));
  expect(find.text('Coffee'), findsNothing, reason: 'shop 7 was removed');

  await tester.pumpWidget(const SizedBox());
  // Let simulated requests end.
  await tester.pump(const Duration(seconds: 1));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 100)),
  );
}
