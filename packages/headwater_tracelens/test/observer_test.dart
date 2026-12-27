import 'dart:convert';

import 'package:headwater/headwater.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:headwater_tracelens/headwater_tracelens.dart';
import 'package:test/test.dart';
import 'package:tracelens/tracelens.dart';

const _secret = 'S3NTINEL';

void main() {
  late TraceLens lens;
  late DataClient client;

  void start({bool cacheHits = false, TraceLens? use}) {
    lens = use ?? TraceLens.localForTesting(productBuild: false);
    client = DataClient(
      config: ClientConfig(
        observers: [TraceLensObserver(lens, cacheHits: cacheHits)],
        defaultPolicy: const QueryPolicy(retry: RetryPolicy.none()),
      ),
    );
    addTearDown(client.close);
    addTearDown(() => lens.dispose());
  }

  List<TraceEvent> spans(String kind) => [
    for (final event in lens.snapshot().events)
      if (event.kind == kind) event,
  ];

  DataQuery<int> query(String name, [Future<int> Function()? load]) =>
      DataQuery(
        key: QueryKey([_secret, name]),
        label: name,
        fetcher: (_) => load?.call() ?? Future.value(1),
      );

  test('a read is a span, inside of the one that needed it', () async {
    start();
    final child = query('child');
    await client.fetch(query('parent', () => client.fetch(child)));
    await settle();
    final [first, second] = spans('headwater.read');
    expect((first.name, second.name), ('child', 'parent'));
    expect(first.parent, second.span);
    expect(first.outcome, Outcome.ok);
    expect(first.attrs['cause'], 'missing');
    expect(first.attrs['query'], isNot(second.attrs['query']));
    expect(
      spans('headwater.fetchSent').map((span) => span.parent),
      containsAll([first.span, second.span]),
    );
  });

  test('a read belongs to the work of the app that asked for it', () async {
    start();
    await lens.trace('checkout', () => client.fetch(query('prices')));
    await settle();
    final app = spans('app.span').single;
    final read = spans('headwater.read').single;
    expect(read.trace, app.trace);
    expect(read.parent, app.span);
  });

  test('failures and writes end their spans', () async {
    start();
    await expectLater(
      client.fetch(query('bad', () => throw StateError(_secret))),
      throwsA(isA<FetchFailure>()),
    );
    await client
        .mutate(DataMutation<int, int>(label: 'save', send: (_, _) => 1), 1)
        .outcome;
    final slow = client.start(
      query(
        'slow',
        () => Future.delayed(const Duration(milliseconds: 5), () => 1),
      ),
    );
    slow.result.ignore();
    await settle();
    slow.cancel();
    await settle();
    final [bad, cancelled] = spans('headwater.read');
    expect(bad.outcome, Outcome.error);
    expect(bad.attrs['reason'], 'exception');
    expect(cancelled.outcome, Outcome.cancelled);
    expect(spans('headwater.write').single.name, 'save');
    expect(jsonEncode(lens.snapshot().toJson()), isNot(contains(_secret)));
  });

  test('reads from memory are shown only if asked for', () async {
    for (final shown in [false, true]) {
      start(cacheHits: shown);
      await client.fetch(query('a'));
      await client.fetch(query('a'));
      await settle();
      expect(spans('headwater.cacheHit'), hasLength(shown ? 1 : 0));
    }
  });

  test('does nothing where TraceLens is off', () async {
    start(use: TraceLens.localForTesting(productBuild: true));
    expect(await client.fetch(query('a')), 1);
    await settle();
    expect(lens.snapshot().events, isEmpty);
  });

  test('a stopped lens leaves the client alone', () async {
    start();
    final read = client.fetch(
      query('a', () async {
        lens.stop();
        return 1;
      }),
    );
    expect(await read, 1);
    await client.fetch(query('b'));
    await settle();
    expect(spans('headwater.read'), isEmpty);
  });
}
