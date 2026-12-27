import 'package:drift/drift.dart' show QueryExecutor;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pos_register/main.dart';
import 'package:pos_register/shop_server.dart';

/// Sells without a connection, cuts the power, loses answers and edits one
/// price on two tills. [open] must return the same database for the same till.
Future<void> runScenario(
  WidgetTester tester,
  QueryExecutor Function(int till) open,
) async {
  final server = ShopServer(delay: const Duration(milliseconds: 20));

  // The database works in real time, which a widget test does not wait for.
  Future<void> until(Finder finder, {String? reason, int tries = 600}) async {
    for (var i = 0; i < tries; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (finder.evaluate().isNotEmpty) return;
    }
    expect(finder, findsWidgets, reason: reason);
  }

  Future<void> tap(Finder finder) async {
    await until(finder);
    await tester.tap(finder);
    await tester.pump();
  }

  Future<void> sellCoffee(int count) async {
    await tap(find.text('Sell'));
    for (var i = 0; i < count; i++) {
      await tap(find.text('Coffee'));
    }
    await tap(find.widgetWithText(FilledButton, 'Charge ${1500 * count} Ks'));
    await until(find.text('Charge 0 Ks'));
  }

  Future<void> setServer(String option) async {
    await tap(find.byTooltip('Server'));
    await tester.pump(const Duration(milliseconds: 500));
    await tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is CheckedPopupMenuItem &&
            (widget.child! as Text).data == option,
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> setPrice(int price) async {
    await tap(find.byTooltip('Change price of Coffee'));
    await until(find.byType(TextField));
    await tester.enterText(find.byType(TextField), '$price');
    await tap(find.text('Save'));
    await tester.pump(const Duration(milliseconds: 500));
    await until(find.textContaining('$price Ks'));
  }

  const done = 'The server has everything';
  await tester.pumpWidget(RegisterApp(server: server, open: open));
  await until(find.text('1500 Ks · 10 left'));
  await until(find.text(done));

  // A sale without a connection survives a power cut and arrives once.
  await tap(find.byType(Switch));
  await sellCoffee(2);
  await until(find.text('Saved here, not sent yet: 1'));
  await until(find.text('1500 Ks · 8 left'));
  await tap(find.byTooltip('Cut the power'));
  await until(find.text('Saved here, not sent yet: 1'));
  expect(find.text('1500 Ks · 8 left'), findsOneWidget);
  expect(server.takings, 0);
  await tap(find.text('Till 2'));
  await until(find.text('1500 Ks · 10 left'));
  await tap(find.text('Till 1'));
  await tap(find.byType(Switch));
  // If the power went out while the sale was being sent, the till waits up to 45
  // seconds before it tries again.
  await until(find.text(done), tries: 3000);
  expect(server.takings, 3000);
  await tap(find.text('Till 2'));
  await until(find.text('1500 Ks · 8 left'), reason: 'the other till sees it');

  // The answer gets lost, so the till asks again.
  await setServer('Lose the next answer');
  await sellCoffee(1);
  await until(find.text('1500 Ks · 7 left'));
  await until(find.text(done));
  expect(server.takings, 4500, reason: 'paid once');

  // Both tills set a price. The second one has to choose.
  await tap(find.byType(Switch));
  await setPrice(1600);
  await tap(find.text('Till 1'));
  await until(find.text('1500 Ks · 7 left'));
  await setPrice(1700);
  await until(find.text(done));
  await tap(find.text('Till 2'));
  await tap(find.byType(Switch));
  await until(find.text('Look at the outbox: 1'));
  await tap(find.text('Outbox'));
  await until(find.text('Someone set 1700 Ks'));
  await tap(find.text('Keep mine'));
  await until(find.text('Sent again as a new one'));
  await tap(find.text('Sell'));
  await until(find.text(done));
  await tap(find.text('Till 1'));
  await until(find.text('1600 Ks · 7 left'));

  // A server without receipts cannot be asked again. The till says so.
  await setServer('Keep receipts');
  await until(find.text('1600 Ks · 7 left'));
  await setServer('Lose the next answer');
  await tap(find.text('Cake'));
  await tap(find.widgetWithText(FilledButton, 'Charge 2500 Ks'));
  await until(find.text('Look at the outbox: 1'));
  await tap(find.text('Outbox'));
  await until(find.text('It is not known whether the server has it'));
  expect(server.takings, 7000);
  await tap(find.text('It has it'));
  await until(find.text('Sale of 2500 Ks'));
  await tap(find.text('Sell'));
  await until(find.text(done));
  expect(server.takings, 7000, reason: 'not sent a second time');
  expect(server.stock('4'), 5);
  // The status can be on screen before the refreshed list.
  await until(find.text('2500 Ks · 5 left'));

  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 200)),
  );
  await tester.pump(const Duration(seconds: 1));
}
