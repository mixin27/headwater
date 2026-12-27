import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_protocol/headwater_protocol.dart';
import 'package:headwater_sync/headwater_sync.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

import 'support/shop.dart';

/// A device with a server that answers as the test says.
final class Device {
  Device(this.adapter) {
    server = serverWith(adapter);
    sync = SyncEngine(
      client,
      store: MemorySyncStore(),
      backend: server.backend,
      collections: [products, sales],
      operations: operations,
      policy: const SyncPolicy(maxRequests: 1),
    );
    addTearDown(() async {
      await sync.close();
      await client.close();
    });
  }

  final FakeAdapter adapter;
  final FakeClock clock = FakeClock();
  late final DataClient client = DataClient(
    scope: const DataScope(principal: 'anna'),
    config: ClientConfig(clock: clock),
  );
  late final HeadwaterServer server;
  late final SyncEngine sync;

  Future<OutboxStatus> statusOf(String id) async =>
      (await sync.outbox()).firstWhere((entry) => entry.id == id).status;

  /// Lets the engine finish what needs no time.
  Future<void> settleAll() async {
    for (var i = 0; i < 60; i++) {
      await settle();
      // Dio needs a few turns of the event loop.
      if (i % 10 == 0) await Future<void>.delayed(Duration.zero);
    }
  }
}

List<String> idsOf(String body) => [
  for (final write in (jsonDecode(body) as Json)['writes']! as List<Object?>)
    (write! as Json)['id']! as String,
];

ResponseBody applied(Iterable<String> ids) => json({
  'results': [
    for (final id in ids)
      {'id': id, 'status': 'applied', 'records': <Object?>[]},
  ],
});

void main() {
  // What can come between a till and its server. None of it says anything about
  // a sale.
  final answers = <String, ResponseBody Function()>{
    'a login page': () => ResponseBody.fromString('<html>Welcome</html>', 200),
    'a refusal by a proxy': () => ResponseBody.fromString('Forbidden', 403),
    'a wrong address': () => ResponseBody.fromString('Not found', 404),
    'a wrong path on the server': () => refusal(404, 'not_found'),
    'a proxy without a server': () => ResponseBody.fromString('', 502),
    'an internal error': () => ResponseBody.fromString('', 500),
    'a server without its database': () => refusal(503, 'unavailable'),
    'too many requests': () => refusal(429, 'rate_limited'),
    'JSON from something else': () => json({'ok': true}),
    'half an answer': () => ResponseBody.fromString('{"results": [{"id"', 200),
    'an answer without results': () => json({'results': <Object?>[]}),
    'an unknown status': () => json({
      'results': [
        {'id': 'w-1', 'status': 'postponed'},
      ],
    }),
    'a record without a revision': () => json({
      'results': [
        {
          'id': 'w-1',
          'status': 'applied',
          'records': [
            {'collection': 'products', 'id': '1', 'value': <String, Object?>{}},
          ],
        },
      ],
    }),
    'an unknown outcome': () => json({
      'results': [
        {'id': 'w-1', 'status': 'unknown'},
      ],
    }),
  };
  for (final MapEntry(key: name, value: answer) in answers.entries) {
    test('$name never ends a sale', () async {
      final device = Device(FakeAdapter((_, _) => answer()));
      await device.sync.add(sell, sale('s-1', '1'), id: 'w-1');
      for (var i = 0; i < 12; i++) {
        await device.settleAll();
        device.clock.advance(const Duration(minutes: 5));
      }
      await device.settleAll();
      expect(device.adapter.requests.length, greaterThan(6));
      expect(await device.statusOf('w-1'), OutboxStatus.waiting);
      device.adapter.answer = (_, body) => applied(idsOf(body));
      await device.sync.syncNow();
      device.clock.advance(const Duration(minutes: 5));
      await device.settleAll();
      expect(await device.statusOf('w-1'), OutboxStatus.confirmed);
    });
  }

  test('the server can ask to sign in or refuse a user', () async {
    final device = Device(FakeAdapter((_, _) => refusal(401, 'x')));
    await device.sync.add(sell, sale('s-1', '1'), id: 'w-1');
    final status = await device.sync.syncNow();
    expect(status.needsSignIn, isTrue);
    expect(await device.statusOf('w-1'), OutboxStatus.waiting);
    device.adapter.answer = (_, _) => refusal(403, 'forbidden');
    device.client.revalidate();
    await device.sync.syncNow();
    expect(await device.statusOf('w-1'), OutboxStatus.rejected);
  });

  test(
    'one write that the server cannot handle does not hold up others',
    () async {
      final device = Device(
        FakeAdapter(
          (_, body) => json({
            'results': [
              for (final id in idsOf(body))
                if (id == 'bad')
                  {'id': id, 'status': 'retry', 'afterMs': 5000}
                else
                  {'id': id, 'status': 'applied', 'records': <Object?>[]},
            ],
          }),
        ),
      );
      await device.sync.add(breakDown, <String, Object?>{}, id: 'bad');
      await device.settleAll();
      for (var i = 0; i < 10; i++) {
        await device.sync.add(sell, sale('s-$i', '1'), id: 'w-$i');
        await device.settleAll();
        expect(await device.statusOf('w-$i'), OutboxStatus.confirmed);
      }
      final before = device.adapter.requests.length;
      device.clock.advance(const Duration(seconds: 4));
      await device.settleAll();
      expect(device.adapter.requests, hasLength(before), reason: 'Too early');
      device.clock.advance(const Duration(seconds: 2));
      await device.settleAll();
      expect(device.adapter.requests, hasLength(before + 1));
      // Nothing happened on the server, so the user can still take it back.
      await device.sync.discard('bad');
      expect(await device.statusOf('bad'), OutboxStatus.discarded);
    },
  );

  test('a queue that does not fit in one request is divided', () async {
    final device = Device(
      FakeAdapter((_, body) {
        expect(utf8.encode(body).length, lessThanOrEqualTo(1024 * 1024));
        return applied(idsOf(body));
      }),
    );
    // Two bytes for each of these letters.
    final long = 'é' * (150 * 1024);
    await device.sync.close();
    final entries = await _entries(10, long);
    final results = await device.server.backend.sendAll!(entries, _context());
    expect(results.values, everyElement(isA<SendAccepted>()));
    expect(device.adapter.requests, hasLength(4));
    expect(
      device.adapter.requests.expand((request) => idsOf(request.$2)),
      entries.map((entry) => entry.id),
    );
  });

  test('if a later part fails, the results of the first are kept', () async {
    final adapter = FakeAdapter((_, body) => applied(idsOf(body)));
    adapter.answer = (_, body) => adapter.requests.length == 1
        ? applied(idsOf(body))
        : ResponseBody.fromString('', 502);
    final entries = await _entries(10, 'é' * (150 * 1024));
    final results = await serverWith(adapter).backend.sendAll!(
      entries,
      _context(),
    );
    expect(results, hasLength(10));
    expect(results.values.whereType<SendAccepted>(), hasLength(3));
    final failures = [
      for (final result in results.values)
        if (result is SendFailed) result.failure.mayHaveBeenApplied,
    ];
    // The second request may have arrived. The others were not sent.
    expect(failures, [true, true, true, false, false, false, false]);
  });

  test(
    'if something allows less than the protocol, smaller requests go',
    () async {
      final adapter = FakeAdapter(
        (_, body) => idsOf(body).length > 2 || body.contains('huge')
            ? refusal(413, 'too_large')
            : applied(idsOf(body)),
      );
      final entries = [...await _entries(5, 'x'), ...await _entries(1, 'huge')];
      final results = await serverWith(adapter).backend.sendAll!(
        entries,
        _context(),
      );
      expect(results.values.whereType<SendAccepted>(), hasLength(5));
      expect((results[entries.last.id]! as SendRefused).code, 'too_large');
    },
  );

  test('a write that is larger than any request is refused at once', () async {
    final adapter = FakeAdapter((_, body) => applied(idsOf(body)));
    final entries = await _entries(1, 'x' * (1024 * 1024));
    final results = await serverWith(adapter).backend.sendAll!(
      entries,
      _context(),
    );
    expect((results.values.single as SendRefused).code, 'too_large');
    expect(adapter.requests, isEmpty);
  });

  test('credentials belong to the scope of the write', () async {
    final device = Device(FakeAdapter((_, body) => applied(idsOf(body))));
    await device.sync.add(sell, sale('s-1', '1'));
    await device.sync.syncNow();
    await device.client.changeScope(const DataScope(principal: 'ben'));
    await device.sync.add(sell, sale('s-2', '1'));
    await device.sync.syncNow();
    expect(device.adapter.requests.map((r) => r.$1.headers['authorization']), [
      'Bearer anna',
      'Bearer ben',
    ]);
  });

  test('a page that cannot be read changes nothing', () async {
    for (final revision in ['0', '-1', 'x', '9007199254740992', null]) {
      final server = serverWith(
        FakeAdapter(
          (_, _) => json({
            'records': [
              {
                'collection': 'products',
                'id': '1',
                'revision': revision,
                'value': <String, Object?>{},
              },
            ],
            'cursor': 'a',
            'hasMore': false,
          }),
        ),
      );
      await expectLater(
        server.backend.pull!(
          'shop',
          null,
          QueryContext(
            scope: const DataScope(),
            cancelSignal: CancelController().signal,
          ),
        ),
        throwsA(isA<DataFormatFailure>()),
        reason: '$revision',
      );
    }
  });
}

MutationContext _context() => MutationContext(
  scope: const DataScope(),
  cancelSignal: CancelController().signal,
  operationId: 'one',
);

/// Makes writes the way a device does, with [text] in each.
Future<List<OutboxEntry>> _entries(int count, String text) async {
  final client = DataClient();
  final sync = SyncEngine(
    client,
    store: MemorySyncStore(),
    backend: SyncBackend(
      send: (_, _) => throw const TransportFailure(TransportProblem.offline),
    ),
    collections: [products, sales],
    operations: operations,
  );
  for (var i = 0; i < count; i++) {
    await sync.add(pay, {'text': text});
  }
  final entries = await sync.outbox();
  await sync.close();
  await client.close();
  return entries.toList();
}
