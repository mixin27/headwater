import 'dart:convert';

import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/headwater_devtools.dart';
import 'package:headwater_devtools/src/connection.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

void main() {
  late FakeClock clock;
  late DataClient client;
  setUp(() {
    clock = FakeClock();
    client = DataClient(config: ClientConfig(clock: clock));
    addTearDown(() => client.close());
  });

  DataQuery<int> query(FakeSource<int> source, [Object key = 'item']) =>
      DataQuery(
        key: QueryKey([key]),
        fetcher: source.fetch,
        label: 'items',
        policy: const QueryPolicy(retry: RetryPolicy.none()),
      );

  Future<void> load(int key) async {
    await client.fetch(
      DataQuery<int>(key: QueryKey([key]), fetcher: (_) => key, label: 'items'),
    );
    await settle();
  }

  group('a recorder', () {
    test('records only between start and stop', () async {
      final recorder = DataRecorder(client);
      await load(1);
      expect(recorder.events, isEmpty);
      recorder
        ..start()
        ..start();
      await load(2);
      expect(recorder.events.map((e) => e.event.kind), [
        DataEventKind.fetchStarted,
        DataEventKind.fetchSent,
        DataEventKind.fetchSucceeded,
      ]);
      recorder.stop();
      await load(3);
      expect(recorder.events, hasLength(3));
      recorder.clear();
      expect(recorder.events, isEmpty);
    });

    test('keeps the newest events and counts the others', () async {
      final recorder = DataRecorder(client, maxEvents: 10)..start();
      for (var i = 0; i < 20; i++) {
        await load(i);
      }
      expect(recorder.events, hasLength(10));
      expect(recorder.dropped, 50);
      expect(recorder.events.last.sequence, 60);
      expect(recorder.after(0).first.sequence, 51);
      expect(recorder.after(55).map((e) => e.sequence), [56, 57, 58, 59, 60]);
      expect(recorder.after(55, limit: 2).map((e) => e.sequence), [56, 57]);
      expect(recorder.after(60), isEmpty);
    });

    test('samples whole requests', () async {
      final recorder = DataRecorder(client, sampling: 0.25)..start();
      for (var i = 0; i < 240; i++) {
        await load(i);
      }
      final traces = DataTrace.group(recorder.events);
      expect(traces.length, inInclusiveRange(55, 65));
      expect(traces.every((trace) => trace.events.length == 3), isTrue);
      expect(recorder.skipped + recorder.events.length, 720);
    });

    test('refuses limits that make no sense', () {
      for (final create in [
        () => DataRecorder(client, maxEvents: 0),
        () => DataRecorder(client, sampling: 0),
        () => DataRecorder(client, sampling: 1.1),
        () => DataRecorder(client, sampling: double.nan),
      ]) {
        expect(create, throwsA(isA<ConfigurationFailure>()));
      }
    });
  });

  test('a report explains loads, and survives JSON', () async {
    final recorder = DataRecorder(client)..start();
    final source = FakeSource<int>();
    final item = query(source);
    final first = client.fetch(item);
    client.fetch(item).ignore();
    await settle();
    clock.advance(const Duration(milliseconds: 40));
    await source.succeed(0, 1);
    await first;
    await client.fetch(item);
    client.invalidate(item.key);
    client.fetch(item).ignore();
    await settle();
    clock.advance(const Duration(milliseconds: 60));
    await source.succeed(1, 2);
    client.fetch(query(source, 'broken')).ignore();
    await settle();
    await source.fail(2, const TransportFailure(TransportProblem.offline));

    final report = await recorder.report();
    final read = DataReport.fromJson(
      jsonDecode(report.toJsonText()) as Map<String, Object?>,
    );
    expect(read.toJsonText(), report.toJsonText());
    expect(read.toText(), report.toText());

    final summary = read.summary;
    expect(summary.causes, {DataCause.missing: 2, DataCause.invalidated: 1});
    expect(summary.sent, 3);
    expect(summary.joined, 1);
    expect(summary.reasons, {'offline': 1});
    expect(summary.firstLoads.median, const Duration(milliseconds: 40));
    expect(summary.refreshes.median, const Duration(milliseconds: 60));

    final traces = DataTrace.group(read.events);
    expect(traces, hasLength(3));
    expect(traces.first.cause, DataCause.missing);
    expect(traces.first.joined, 1);
    expect(traces[1].cause, DataCause.invalidated);
    expect(traces[1].end?.kind, DataEventKind.fetchSucceeded);
    expect(traces.last.reason, 'offline');
    expect(
      report.toText(),
      allOf(contains('fetchStarted, items'), contains('invalidated')),
    );
  });

  test('unknown events and parts of another version are left out', () {
    final report = DataReport.fromJson({
      'parts': [
        {
          'name': 'new',
          'facts': {'a': 1, 'b': null},
          'items': <Object>[3],
        },
        {'name': 5},
      ],
      'events': [
        {'seq': 1, 'at': 2, 'kind': 'fetchSent', 'cause': 'boredom'},
        {'seq': 2, 'at': 2, 'kind': 'teleported'},
        'text',
      ],
    });
    expect(report.parts.single.facts, {'a': 1});
    expect(report.events.single.event.cause, isNull);
  });

  test('a spread picks the right values', () {
    final spread = Spread.of([
      for (var i = 100; i >= 1; i--) Duration(milliseconds: i),
    ]);
    expect(spread.median, const Duration(milliseconds: 50));
    expect(spread.p95, const Duration(milliseconds: 95));
    expect(Spread.of(const []).p95, isNull);
  });

  group('DevTools', () {
    test('reads events page by page', () async {
      final connection = connectDevTools(client, name: 'shop');
      addTearDown(connection.close);
      final hello = Service.hello();
      final id = '${((hello['clients']! as List).single as Map)['id']}';
      expect((hello['clients']! as List).single, containsPair('name', 'shop'));
      for (var i = 0; i < 200; i++) {
        await load(i);
      }
      var after = 0;
      final seen = <int>[];
      while (true) {
        final page = Service.events({'client': id, 'after': '$after'});
        seen.addAll(
          DataReport.parseEvents(page['events']).map((e) => e.sequence),
        );
        after = page['last']! as int;
        if (page['hasMore'] == false) break;
      }
      expect(seen, [for (var i = 1; i <= 600; i++) i]);

      final parts = DataReport.parseParts(
        (await Service.state({'client': id}))['parts'],
      );
      expect(parts.first.name, 'queries');
      expect(parts.first.facts['inMemory'], 200);
    });

    test('stops, clears and starts a recording', () async {
      final connection = connectDevTools(client);
      addTearDown(connection.close);
      final id =
          '${((Service.hello()['clients']! as List).single as Map)['id']}';
      Service.record({'client': id, 'action': 'stop'});
      await load(1);
      expect(connection.recorder!.events, isEmpty);
      Service.record({'client': id, 'action': 'start'});
      await load(2);
      expect(connection.recorder!.events, hasLength(3));
      Service.record({'client': id, 'action': 'clear'});
      expect(connection.recorder!.events, isEmpty);
      // The reader is ahead of an empty recording.
      expect(
        Service.events({'client': id, 'after': '3'}),
        allOf(containsPair('last', 3), containsPair('hasMore', false)),
      );
    });

    test('forgets a client that is closed', () async {
      final connection = connectDevTools(client);
      addTearDown(connection.close);
      final id =
          '${((Service.hello()['clients']! as List).single as Map)['id']}';
      await client.close();
      expect(await Service.state({'client': id}), {'isGone': true});
      expect(Service.hello()['clients'], isEmpty);
      expect(Service.events({'client': id}), {'isGone': true});
      expect(Service.events({}), {'isGone': true});
    });
  });
}
