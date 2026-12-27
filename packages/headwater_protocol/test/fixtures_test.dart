@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:headwater/headwater.dart';
import 'package:headwater_sync/headwater_sync.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

import 'support/shop.dart';

/// Replays the shared conversations: the client must send exactly the requests
/// of a fixture, and understand its answers.
void main() {
  final directory = Directory('../../protocol/v1/fixtures');
  var replayed = 0;
  for (final file in directory.listSync().whereType<File>()) {
    final name = file.uri.pathSegments.last.replaceAll('.json', '');
    final fixture = jsonDecode(file.readAsStringSync()) as Json;
    final steps = (fixture['steps']! as List<Object?>).cast<Json>();
    test(name, () async {
      // What a server would have chosen.
      final saved = <String, String>{};
      Object? settle(Object? value) => switch (value) {
        {r'$save': final String name} => saved[name] = 'text $name',
        {r'$use': final String name} => saved[name] ?? 'text $name',
        {r'$any': 'number'} => 1234,
        {r'$any': 'boolean'} => true,
        final Json object => object.map((k, v) => MapEntry(k, settle(v))),
        final List<Object?> list => list.map(settle).toList(),
        _ => value,
      };
      for (final (i, step) in steps.indexed) {
        final where = 'step ${i + 1}';
        final request = step['request'] as Json?;
        if (request == null) continue;
        final response = step['response']! as Json;
        final query = settle(request['query'] ?? <String, Object?>{})! as Json;
        final answer = settle(response['body']);
        final adapter = FakeAdapter(
          (_, _) => json(answer, status: response['status']! as int),
        );
        final server = serverWith(
          adapter,
          pageSize: int.tryParse('${query['limit']}'),
        );
        final scope = DataScope(principal: step['as'] as String? ?? '');
        switch (request['path']) {
          case '/v1/capabilities':
            final offer = await server.capabilities(scope: scope);
            expect(offer.operations['products.edit'], {1});
            expect(offer.sendsHints, isTrue);
          case '/v1/pull'
              when query['feed'] == 'shop' && query['limit'] != '-1':
            await _checkPull(server.backend, scope, query, answer, response);
            final (sent, _) = adapter.requests.single;
            expect(sent.method, 'GET', reason: where);
            expect(sent.uri.path, '/sync/v1/pull', reason: where);
            expect(sent.uri.queryParameters, query, reason: where);
          case '/v1/push' when request['method'] == 'POST':
            final writes = (request['body'] as Json?)?['writes'];
            if (writes is! List<Object?>) continue;
            // A device never has the same write twice in one request.
            final sendable = {
              for (final write in writes.cast<Json>())
                if (_canBeMade(write)) write['id']: write,
            }.values.toList();
            if (sendable.isEmpty) continue;
            final entries = [
              for (final write in sendable) await _entryFor(write),
            ];
            final outcome = server.backend.sendAll!(
              entries,
              MutationContext(
                scope: scope,
                cancelSignal: CancelController().signal,
                operationId: 'one',
              ),
            );
            if (response['status'] == 401) {
              await expectLater(outcome, throwsA(isA<AccessFailure>()));
              continue;
            }
            final results = await outcome;
            final (sent, body) = adapter.requests.single;
            expect(sent.uri.toString(), 'http://test/sync/v1/push');
            expect(sent.headers['content-type'], 'application/json');
            expect(sent.headers['authorization'], 'Bearer ${step['as']}');
            expect(jsonDecode(body), {'writes': sendable}, reason: where);
            final expected = ((answer! as Json)['results']! as List<Object?>)
                .cast<Json>();
            for (final write in sendable) {
              _checkResult(
                results[write['id']]!,
                expected.firstWhere((result) => result['id'] == write['id']),
              );
            }
          default:
            continue;
        }
        replayed++;
      }
    });
  }
  tearDownAll(() => expect(replayed, greaterThan(50)));
}

Future<void> _checkPull(
  SyncBackend backend,
  DataScope scope,
  Json query,
  Object? answer,
  Json response,
) async {
  final page = backend.pull!(
    'shop',
    query['cursor'] as String?,
    QueryContext(scope: scope, cancelSignal: CancelController().signal),
  );
  switch (response['status']) {
    case 200:
      final json = answer! as Json;
      final PullPage(:records, :cursor, :hasMore, :isExpired) = await page;
      expect(isExpired, isFalse);
      expect(cursor, json['cursor']);
      expect(hasMore, json['hasMore']);
      expect(records.map(_toJson), json['records']);
    case 410:
      expect((await page).isExpired, isTrue);
    default:
      await expectLater(page, throwsA(isA<AccessFailure>()));
  }
}

void _checkResult(SendResult result, Json json) {
  switch (json['status']) {
    case 'applied':
      result as SendAccepted;
      expect(
        result.records.map((record) => _toJson(record, without: json['id'])),
        json['records'],
      );
      expect(
        result.records.every((record) => record.writes.contains(json['id'])),
        isTrue,
      );
      expect([
        for (final MapEntry(:key, :value) in result.ids.entries)
          {'collection': key.collection, 'id': key.id, 'assigned': value},
      ], json['ids'] ?? isEmpty);
    case 'rejected':
      expect((result as SendRefused).code, json['code']);
    case 'conflict':
      expect((result as SendConflict).records.map(_toJson), json['records']);
    case 'retry':
      final failure = (result as SendFailed).failure as TransportFailure;
      expect(failure.mayHaveBeenApplied, isFalse);
      expect(failure.canRetry, isTrue);
      expect(failure.retryAfter, const Duration(milliseconds: 1234));
    default:
      fail('Unknown status ${json['status']}');
  }
}

Json _toJson(RemoteRecord record, {Object? without}) {
  final writes = record.writes.where((id) => id != without).toList();
  return {
    'collection': record.ref.collection,
    'id': record.ref.id,
    'revision': ?record.revision?.toString(),
    if (record.data case final data?) 'value': data else 'removed': true,
    if (writes.isNotEmpty) 'writes': writes,
  };
}

/// Some writes in the fixtures are wrong on purpose.
bool _canBeMade(Json write) {
  final list = write['operations']! as List<Object?>;
  return write['id'] != null &&
      list.isNotEmpty &&
      list.cast<Json>().every(
        (operation) =>
            operation['version'] == 1 &&
            operations.any((each) => each.name == operation['name']),
      );
}

/// Makes the write on a device, and returns it as the backend gets it.
Future<OutboxEntry> _entryFor(Json write) async {
  final client = DataClient();
  late final OutboxEntry entry;
  var isSent = false;
  final sync = SyncEngine(
    client,
    store: MemorySyncStore(),
    collections: [products, sales],
    operations: operations,
    backend: SyncBackend.batched(
      acceptsGroups: true,
      sendAll: (entries, _) async {
        entry = entries.single;
        isSent = true;
        return {entry.id: const SendRefused()};
      },
    ),
  );
  await sync.receive([
    for (final base in (write['bases']! as List<Object?>).cast<Json>())
      if (base['revision'] case final String revision)
        RemoteRecord(products.ref(base['id']! as String), {
          'id': base['id'],
          'name': 'Old',
          'price': 1,
          'stock': 1,
        }, revision: int.parse(revision)),
  ]);
  await sync.addGroup([
    for (final operation
        in (write['operations']! as List<Object?>).cast<Json>())
      _callFor(operation),
  ], id: write['id']! as String);
  await sync.syncNow();
  expect(isSent, isTrue);
  await sync.close();
  await client.close();
  return entry;
}

SyncCall<Object?> _callFor(Json operation) {
  final input = operation['input']! as Json;
  final known = operations.firstWhere((o) => o.name == operation['name']);
  if (known is SyncOperation<Json>) return known.call(input);
  final id = input['id']! as String;
  final fields = input['fields']! as Json;
  switch (input['kind']) {
    case 'create':
      return productEdits.create({'id': id, ...fields});
    case 'remove':
      return productEdits.remove(id);
    default:
      final before = {'id': id, for (final name in fields.keys) name: null};
      return productEdits.change(before, {...before, ...fields});
  }
}
