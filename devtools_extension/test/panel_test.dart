import 'package:flutter_test/flutter_test.dart';
import 'package:headwater/headwater.dart';
// The panel talks to the same code that answers in an app.
// ignore: implementation_imports
import 'package:headwater_devtools/src/connection.dart';
import 'package:headwater_devtools_extension/src/inspector.dart';
import 'package:headwater_devtools_extension/src/panel.dart';
import 'package:material_ui/material_ui.dart';

const _secret = 'S3NTINEL';

Future<Map<String, Object?>> _answer(
  String method,
  Map<String, String> arguments,
) => Service.methods[method]!(arguments);

void main() {
  Future<Inspector> open(
    WidgetTester tester, {
    ServiceCall call = _answer,
    void Function(String text)? copy,
  }) async {
    tester.view
      ..physicalSize = const Size(1400, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final inspector = Inspector(call);
    addTearDown(inspector.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: InspectorPanel(inspector, copy: copy ?? (_) {})),
      ),
    );
    await inspector.refresh();
    await tester.pumpAndSettle();
    return inspector;
  }

  DataClient client({String name = 'shop'}) {
    final client = DataClient(
      scope: const DataScope(tenant: _secret, principal: _secret),
    );
    final connection = connectDevTools(client, name: name);
    addTearDown(() async {
      connection.close();
      await client.close();
    });
    return client;
  }

  DataQuery<String> query(String label, [Future<String> Function()? load]) =>
      DataQuery(
        key: QueryKey([_secret, label]),
        label: label,
        policy: const QueryPolicy(retry: RetryPolicy.none()),
        fetcher: (_) => load?.call() ?? Future.value(_secret),
      );

  void expectNoSecret() =>
      expect(find.textContaining(_secret, findRichText: true), findsNothing);

  testWidgets('shows why data was loaded, without private data', (
    tester,
  ) async {
    final shop = client();
    final prices = query('prices');
    await shop.fetch(query('cart', () => shop.fetch(prices)));
    shop.invalidate(prices.key);
    await shop.fetch(prices);
    await expectLater(
      shop.fetch(query('broken', () => throw StateError(_secret))),
      throwsA(isA<FetchFailure>()),
    );
    String? copied;
    await open(tester, copy: (text) => copied = text);

    expect(find.text('no data yet'), findsNWidgets(3));
    expect(find.text('marked out of date'), findsOneWidget);
    expect(find.text('Failed: Exception'), findsOneWidget);
    expectNoSecret();

    await tester.tap(find.text('cart'));
    await tester.pumpAndSettle();
    expect(find.text('Needed because: no data yet'), findsOneWidget);
    await tester.tap(find.text('Needed prices'));
    await tester.pumpAndSettle();
    expect(find.text('Needed by cart'), findsOneWidget);
    expectNoSecret();

    for (final tab in ['Queries', 'Events']) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      expect(find.text('prices'), findsWidgets);
      expectNoSecret();
    }
    await tester.tap(find.text('Copy report'));
    expect(copied, allOf(contains('prices'), isNot(contains(_secret))));
  });

  testWidgets('draws a bar for the time that a request took', (tester) async {
    final shop = client();
    await tester.runAsync(
      () => shop.fetch(
        query('slow', () async {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          return '';
        }),
      ),
    );
    await open(tester);
    final bar = find.descendant(
      of: find.byWidgetPredicate(
        (widget) =>
            widget is Tooltip && (widget.message ?? '').startsWith('Waited'),
      ),
      matching: find.byType(ColoredBox),
    );
    // The part for running comes last.
    final size = tester.getSize(bar.last);
    expect(size.height, 10);
    expect(size.width, greaterThan(100));
  });

  testWidgets('filters, stops and clears', (tester) async {
    final shop = client();
    await shop.fetch(query('prices'));
    await shop.fetch(query('cart'));
    final inspector = await open(tester);
    await tester.enterText(find.byType(TextField), 'car');
    await tester.pumpAndSettle();
    expect(find.text('prices'), findsNothing);
    expect(find.text('cart'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await shop.fetch(query('orders'));
    await inspector.refresh();
    await tester.pumpAndSettle();
    expect(find.text('orders'), findsNothing);
    await tester.tap(find.text('Record'));
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('No requests yet.'), findsOneWidget);
    await shop.fetch(query('news'));
    await inspector.refresh();
    await tester.pumpAndSettle();
    expect(find.text('news'), findsOneWidget);
  });

  testWidgets('switches between clients', (tester) async {
    final first = client(name: 'first');
    final second = client(name: 'second');
    await first.fetch(query('a'));
    await second.fetch(query('b'));
    final inspector = await open(tester);
    expect(find.text('b'), findsOneWidget);
    await tester.tap(find.text('second'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('first').last);
    await tester.pumpAndSettle();
    await inspector.refresh();
    await tester.pumpAndSettle();
    expect(find.text('a'), findsOneWidget);
    expect(find.text('b'), findsNothing);
  });

  testWidgets('says what to do without a client', (tester) async {
    await open(
      tester,
      call: (_, _) => throw const Unreachable('No app is connected.'),
    );
    expect(find.text('No app is connected.'), findsOneWidget);
    expect(find.text('connectDevTools(client);'), findsOneWidget);
  });

  testWidgets('starts again after the app restarted', (tester) async {
    var isDown = false;
    final shop = client();
    await shop.fetch(query('prices'));
    final inspector = await open(
      tester,
      call: (method, arguments) => isDown
          ? throw const Unreachable('The app did not answer.')
          : _answer(method, arguments),
    );
    isDown = true;
    await inspector.refresh();
    await tester.pumpAndSettle();
    expect(find.text('The app did not answer.'), findsOneWidget);
    isDown = false;
    await inspector.refresh();
    await tester.pumpAndSettle();
    expect(find.text('prices'), findsOneWidget);
  });

  testWidgets('refuses an app with another version', (tester) async {
    await open(tester, call: (_, _) async => {'protocol': 99});
    expect(find.textContaining('another version'), findsOneWidget);
  });
}
