import 'package:drift/drift.dart' show QueryExecutor;
import 'package:feed/feed_api.dart';
import 'package:feed/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Scrolls, edits, is refused, searches, loses the connection and restarts.
/// [open] must return the same database each time.
Future<void> runScenario(
  WidgetTester tester,
  QueryExecutor Function() open,
) async {
  final api = FeedApi(delay: const Duration(milliseconds: 50));

  // The database works in real time, which a widget test does not wait for.
  Future<void> until(Finder finder, {bool isGone = false}) async {
    for (var i = 0; i < 300; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (finder.evaluate().isEmpty == isGone) return;
    }
    expect(finder, isGone ? findsNothing : findsWidgets);
  }

  Future<void> edit(String button, String text) async {
    await tester.tap(find.byTooltip(button));
    await until(find.byType(AlertDialog));
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      text,
    );
    await tester.tap(find.text('Save'));
    await until(find.byType(AlertDialog), isGone: true);
  }

  Future<void> openArticle(String title) async {
    await tester.tap(find.text(title));
    await until(find.byTooltip('Edit title'));
    // Wait until the page stops moving.
    await tester.pump(const Duration(seconds: 1));
    await until(find.textContaining('This is the text of article 2000'));
  }

  Future<void> scroll(double by) async {
    await tester.drag(find.byType(CustomScrollView), Offset(0, by));
    await until(find.byType(ListTile));
  }

  await tester.pumpWidget(FeedApp(api: api, open: open));
  await until(find.text('Up to date'));
  expect(find.text('Coffee news 2000'), findsOneWidget);
  expect(find.text('Aye'), findsWidgets);

  // Far enough to remove the first pages from memory, and back.
  for (var i = 0; i < 40; i++) {
    await scroll(-400);
  }
  expect(find.text('Coffee news 2000'), findsNothing);
  for (var i = 0; i < 41; i++) {
    await scroll(400);
  }
  await until(find.text('Coffee news 2000'));

  await openArticle('Coffee news 2000');
  await edit('Edit title', 'Fresh coffee');
  await edit('Edit author', 'Aye Aye');
  await until(find.text('Saving'), isGone: true);

  await tester.pageBack();
  await until(find.text('Feed'));
  await until(find.byTooltip('Edit title'), isGone: true);
  expect(find.text('Fresh coffee'), findsOneWidget);
  expect(find.text('Aye'), findsNothing, reason: 'all rows share the author');
  expect(find.text('Aye Aye'), findsWidgets);

  await tester.tap(find.byType(Switch).last);
  await tester.pump();
  await openArticle('Fresh coffee');
  await edit('Edit title', 'Refused');
  await until(find.text('The change was not saved'));
  expect(find.text('Fresh coffee'), findsOneWidget);
  expect(find.text('Refused'), findsNothing);
  await tester.pageBack();
  await until(find.byTooltip('Edit title'), isGone: true);

  await tester.enterText(find.byType(TextField), 'mango');
  await until(find.textContaining('Rice'), isGone: true);
  await until(find.text('Mango news 1999'));
  expect(find.textContaining('Tea'), findsNothing);
  await tester.enterText(find.byType(TextField), '');
  await until(find.text('Fresh coffee'));
  await until(find.text('Up to date'));

  await tester.tap(find.byType(Switch).first);
  await tester.pump();
  await tester.tap(find.byTooltip('Restart'));
  await until(find.text('No connection. Showing saved articles'));
  expect(find.text('Fresh coffee'), findsOneWidget);
  expect(find.text('Aye Aye'), findsWidgets);

  await tester.pumpWidget(const SizedBox());
  // Let simulated requests end.
  await tester.pump(const Duration(seconds: 1));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 100)),
  );
}
