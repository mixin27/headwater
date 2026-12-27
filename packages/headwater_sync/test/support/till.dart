import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_sync/headwater_sync.dart';

import 'shop.dart';

/// Real time, moved forward so that a test does not have to wait for leases.
final class _LaterClock implements Clock {
  _LaterClock(this.offset);

  final Duration offset;
  final SystemClock _clock = SystemClock();

  @override
  DateTime nowUtc() => _clock.nowUtc().add(offset);

  @override
  Duration elapsed() => _clock.elapsed();

  @override
  Timer schedule(Duration delay, void Function() callback) =>
      _clock.schedule(delay, callback);
}

/// A till that sells without a pause until it is killed.
///
/// Arguments: database file, port of the server, number of this run, and `sell`
/// or `finish`.
Future<void> main(List<String> arguments) async {
  final [file, port, run, mode] = arguments;
  final http = HttpClient();
  Future<Json> post(String path, Object? body) async {
    try {
      final request = await http.post('127.0.0.1', int.parse(port), path);
      request.write(jsonEncode(body));
      final response = await request.close();
      final text = await utf8.decodeStream(response);
      return jsonDecode(text) as Json;
    } on IOException catch (error) {
      throw TransportFailure(TransportProblem.interrupted, cause: error);
    }
  }

  List<RemoteRecord> read(Object? json) => [
    for (final item in json! as List<Object?>)
      if (item case [
        final String collection,
        final String id,
        final Json data,
        final int revision,
      ])
        RemoteRecord(RecordRef(collection, id), data, revision: revision),
  ];

  final database = HeadwaterDatabase(NativeDatabase(File(file)));
  final client = DataClient(
    config: ClientConfig(clock: _LaterClock(Duration(minutes: int.parse(run)))),
  );
  final sync = SyncEngine(
    client,
    store: DriftSyncStore(database),
    backend: SyncBackend(
      send: (entry, _) async {
        final answer = await post('/send', {
          'id': entry.id,
          'operations': [
            for (final operation in entry.operations)
              [operation.name, operation.input],
          ],
        });
        return SendAccepted(records: read(answer['records']));
      },
      pull: (_, cursor, _) async {
        final page = await post('/pull', {'cursor': cursor});
        return PullPage(
          read(page['records']),
          cursor: page['cursor']! as String,
          hasMore: page['hasMore']! as bool,
        );
      },
      remembersFor: const Duration(days: 1),
    ),
    collections: [products, sales],
    operations: [sell],
    feeds: everything,
    policy: const SyncPolicy(
      baseDelay: Duration(milliseconds: 5),
      maxDelay: Duration(milliseconds: 50),
    ),
  );
  if (mode == 'sell') {
    for (var i = 0; ; i++) {
      final id = '$run-$i';
      await sync.add(sell, Sale(id, 'a'), id: id);
      // Only now the customer gets the receipt.
      stdout.writeln(id);
      await stdout.flush();
      // The database and the output of this program work without the event
      // loop, so the network would never get a turn.
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }
  while (!(await sync.syncNow()).isDone) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  final check = await database.customSelect('PRAGMA integrity_check').get();
  stdout.writeln(
    jsonEncode({
      'integrity': check.single.data.values.single,
      'stock': (await sync.read(products, 'a'))!.value.stock,
      'sales': [for (final sale in await sync.readAll(sales)) sale.id],
      'confirmed': [
        for (final entry in await sync.outbox())
          if (entry.status == OutboxStatus.confirmed) entry.id,
      ],
    }),
  );
  await sync.close();
  await client.close();
  await database.close();
  http.close();
}
