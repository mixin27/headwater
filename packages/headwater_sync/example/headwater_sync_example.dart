import 'package:drift/native.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_sync/headwater_sync.dart';

typedef Json = Map<String, Object?>;

final shelves = SyncCollection<Json>(
  name: 'shelves',
  id: (shelf) => shelf['id']! as String,
  toJson: (shelf) => shelf,
  fromJson: (json) => json,
);

final take = SyncOperation<Json>(
  name: 'take',
  toJson: (json) => json,
  fromJson: (json) => json,
  inOrder: false,
  changes: (input) => [
    shelves.patch(input['shelf']! as String, (shelf) => takeFrom(shelf, input)),
  ],
);

Json takeFrom(Json shelf, Json input) => {
  ...shelf,
  'left': (shelf['left']! as int) - (input['count']! as int),
};

/// A made-up server. It does each write once, and loses its first answer.
class ShelfServer {
  bool isReachable = true;
  bool _losesAnswer = true;
  Json _shelf = {'id': 'tea', 'left': 10};
  int _revision = 1;
  final Map<String, SendResult> _receipts = {};

  RemoteRecord get _record =>
      RemoteRecord(shelves.ref('tea'), _shelf, revision: _revision);

  Future<SendResult> send(OutboxEntry entry) async {
    if (!isReachable) throw const TransportFailure(TransportProblem.offline);
    final result = _receipts.putIfAbsent(entry.id, () {
      _shelf = takeFrom(_shelf, entry.operations.single.input);
      _revision++;
      return SendAccepted(records: [_record]);
    });
    if (_losesAnswer) {
      _losesAnswer = false;
      print('The answer gets lost');
      throw const TransportFailure(TransportProblem.interrupted);
    }
    return result;
  }

  Future<PullPage> changes(String? cursor) async {
    if (!isReachable) throw const TransportFailure(TransportProblem.offline);
    return PullPage([
      if (cursor != '$_revision') _record,
    ], cursor: '$_revision');
  }
}

Future<void> main() async {
  final server = ShelfServer();
  // An app would use a file.
  final database = HeadwaterDatabase(NativeDatabase.memory());
  final client = DataClient();
  final sync = SyncEngine(
    client,
    store: DriftSyncStore(database),
    backend: SyncBackend(
      send: (entry, context) => server.send(entry),
      pull: (feed, cursor, context) => server.changes(cursor),
      remembersFor: const Duration(days: 1),
    ),
    collections: [shelves],
    operations: [take],
    feeds: const [
      SyncFeed('shop', collections: {'shelves'}),
    ],
  );
  Future<void> show(String when) async {
    final shelf = await sync.read(shelves, 'tea');
    final status = await sync.status();
    print('$when: ${shelf!.value['left']} left, ${status.unsent} unsent');
  }

  await sync.syncNow();
  await show('Loaded');
  server.isReachable = false;
  await sync.add(take, {'shelf': 'tea', 'count': 3});
  await show('Without a connection');
  server.isReachable = true;
  await sync.syncNow();
  await sync.syncNow();
  await show('Sent twice, done once');

  await sync.close();
  await client.close();
  await database.close();
}
