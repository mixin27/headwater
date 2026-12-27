import 'dart:async';

import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/headwater_devtools.dart';
import 'package:headwater_devtools/src/connection.dart';
import 'package:headwater_entities/headwater_entities.dart';
import 'package:headwater_realtime/headwater_realtime.dart';
import 'package:headwater_sync/headwater_sync.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

/// Appears in everything that is private, and must appear nowhere else.
const secret = 'S3NTINEL';

final class _Item {
  const _Item(this.id, this.name);

  final String id;
  final String name;

  @override
  String toString() => '$secret $id $name';
}

final class _Leaky implements Exception {
  @override
  String toString() => 'token $secret';
}

final class _Broken implements DataObserver {
  @override
  void onEvent(DataEvent event) => throw _Leaky();
}

void main() {
  /// Does something of everything, and returns the results that a user sees.
  Future<List<Object?>> work(
    DataClient client,
    EntityStore records,
    FakeClock clock,
  ) async {
    final results = <Object?>[];
    final items = EntityType<_Item>('items', id: (item) => item.id);
    final list = DataQuery<List<_Item>>.withInfo(
      key: QueryKey([secret, 'list']),
      tags: const {secret},
      group: '$secret.example',
      label: 'list',
      entities: items.list,
      fetcher: (_) => const Fetched([
        _Item('$secret-1', secret),
      ], info: ResponseInfo(validators: Validators(etag: secret))),
    );
    results.add((await client.fetch(list)).single.name);
    results.add((await client.fetch(list)).single.name);

    final failures = <Exception>[
      _Leaky(),
      const RejectedFailure(statusCode: 422, code: secret, details: secret),
      TransportFailure(
        TransportProblem.rateLimited,
        statusCode: 429,
        cause: _Leaky(),
      ),
      const DataFormatFailure(cause: secret),
      const AccessFailure(AccessProblem.forbidden),
    ];
    for (final (index, failure) in failures.indexed) {
      final query = DataQuery<String>(
        key: QueryKey([secret, index]),
        group: '$secret.example',
        policy: const QueryPolicy(retry: RetryPolicy.none()),
        fetcher: (_) => throw failure,
      );
      for (final mode in [ReadMode.cacheFirst, ReadMode.noStore]) {
        try {
          await client.fetch(query, mode: mode);
        } on DataFailure catch (failure) {
          results.add(failure.runtimeType);
        }
      }
      final outcome = await client
          .mutate(
            DataMutation<String, String>(
              send: (_, _) => throw failure,
              lane: (_) => secret,
              retry: const RetryPolicy.none(),
              edits: (_) => [items.patch('$secret-1', (item) => item)],
            ),
            secret,
            operationId: '$secret-$index',
          )
          .outcome;
      results.add(outcome.runtimeType);
    }

    final live = LiveHub(client);
    final source = FakeLiveSource<String>();
    final states = <String?>[];
    live
        .watch(
          LiveView<String, String>(
            key: QueryKey([secret, 'live']),
            label: 'live',
            source: source,
            delivery: LiveDelivery.every,
            load: (_) => const LiveSnapshot(secret, through: 1),
            apply: (value, events) => value,
          ),
        )
        .listen((state) => states.add(state.valueOrNull));
    await settle();
    source.last
      ..ready()
      ..send(const LiveEvent(secret, position: 2, id: secret))
      ..send(const LiveEvent(secret, position: 9))
      ..drop(_Leaky());
    await settle();
    results.add(states.last);

    final notes = SyncCollection<String>(
      name: 'notes',
      id: (note) => note,
      toJson: (note) => {'text': note},
      fromJson: (json) => json['text']! as String,
    );
    final write = SyncOperation<String>(
      name: 'write',
      toJson: (note) => {'text': note},
      fromJson: (json) => json['text']! as String,
      changes: (note) => [notes.put(note)],
    );
    final answers = [
      () => throw const RejectedFailure(code: secret, details: secret),
      () => throw _Leaky(),
    ];
    final sync = SyncEngine(
      client,
      store: MemorySyncStore(),
      backend: SyncBackend(
        send: (_, _) async =>
            answers.isEmpty ? const SendAccepted() : answers.removeAt(0)(),
      ),
      collections: [notes],
      operations: [write],
    );
    for (var i = 0; i < 3; i++) {
      await sync.add(write, '$secret-$i', id: '$secret-$i');
      for (var j = 0; j < 40; j++) {
        await settle();
      }
    }
    results.add([for (final entry in await sync.outbox()) entry.status]);
    return results;
  }

  Future<(DataClient, List<Object?>)> run(List<DataObserver> observers) async {
    final clock = FakeClock();
    final records = EntityStore();
    final client = DataClient(
      scope: const DataScope(tenant: secret, principal: secret),
      config: ClientConfig(
        clock: clock,
        entities: records,
        store: MemoryCacheStore(),
        observers: observers,
        adaptsToServer: true,
      ),
    );
    addTearDown(client.close);
    return (client, await work(client, records, clock));
  }

  test('nothing private is in events, reports or what DevTools gets', () async {
    final observer = RecordingObserver();
    final clock = FakeClock();
    final records = EntityStore();
    final client = DataClient(
      scope: const DataScope(tenant: secret, principal: secret),
      config: ClientConfig(
        clock: clock,
        entities: records,
        store: MemoryCacheStore(),
        observers: [observer],
        adaptsToServer: true,
      ),
    );
    addTearDown(client.close);
    final printed = <String>[];
    late DataReport report;
    late DevToolsConnection connection;
    await runZoned(
      () async {
        connection = connectDevTools(client);
        await work(client, records, clock);
        report = await connection.recorder!.report();
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => printed.add(line),
      ),
    );
    addTearDown(connection.close);

    // Otherwise the test would prove nothing.
    expect(report.parts.map((part) => part.name), [
      'queries',
      'requests',
      'limits',
      'records',
      'live',
      'sync',
    ]);
    for (final part in report.parts) {
      if (part.name != 'requests') expect(part.items, isNotEmpty);
    }
    expect(observer.kinds.toSet().length, greaterThan(12));
    expect(report.summary.reasons.keys, contains('exception'));

    final id = '${((Service.hello()['clients']! as List).single as Map)['id']}';
    final everything = [
      ...observer.events,
      report.toJsonText(),
      report.toText(maxEvents: 5000),
      Service.hello(),
      Service.events({'client': id}),
      await Service.state({'client': id}),
      ...printed,
    ];
    for (final output in everything) {
      expect('$output', isNot(contains(secret)));
    }
    expect(printed, isEmpty);
  });

  test('an observer that fails does not change results', () async {
    final (_, plain) = await run([]);
    final (_, watched) = await run([_Broken(), RecordingObserver()]);
    expect(watched, plain);
    expect(plain.toString(), contains(secret));
  });
}
