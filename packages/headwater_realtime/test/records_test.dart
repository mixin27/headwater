import 'dart:async';

import 'package:headwater_entities/headwater_entities.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

typedef Product = ({int id, String name, int stock, int version});

Product product(int id, String name, int version, {int stock = 0}) =>
    (id: id, name: name, stock: stock, version: version);

/// What the server sends. Without a product the record was removed.
typedef Change = ({int id, Product? product, int version, String? operation});

void main() {
  late EntityStore records;
  late Harness h;
  late FakeLiveSource<Change> source;
  late FakeSource<List<Product>> list;
  late FakeSource<Product> one;
  final versioned = EntityType<Product>(
    'product',
    id: (p) => p.id,
    revision: (p) => p.version,
  );
  final unversioned = EntityType<Product>('product', id: (p) => p.id);
  late EntityType<Product> type;

  DataQuery<List<Product>> products() => DataQuery(
    key: QueryKey(const ['products']),
    fetcher: list.fetch,
    entities: type.list,
    tags: const {'products'},
  );

  LiveFeed<Change> feed() => LiveFeed(
    key: QueryKey(const ['changes']),
    source: source,
    delivery: LiveDelivery.every,
    onEvents: (_, events) {
      for (final LiveEvent(data: change) in events) {
        final product = change.product;
        records.commit([
          product == null
              ? type.remove(
                  change.id,
                  revision: identical(type, versioned) ? change.version : null,
                )
              : type.put(product),
        ], operationId: change.operation);
      }
    },
    reload: (_) {
      h.client.invalidateTags({'products'});
      return null;
    },
  );

  Future<void> send(int position, Change change) async {
    source.last.send(LiveEvent(change, position: position));
    await h.advance(tick);
  }

  Change put(Product p, {String? operation}) =>
      (id: p.id, product: p, version: p.version, operation: operation);
  Change removed(int id, int version) =>
      (id: id, product: null, version: version, operation: null);

  List<Product>? shown() => h.client.peek(products()).valueOrNull;

  /// Connects before anything is loaded, so nothing is loaded twice.
  Future<void> begin(EntityType<Product> chosen) async {
    type = chosen;
    h.hub.watch(feed()).listen((_) {});
    await settle();
    source.last.ready(position: 0);
    await settle();
    h.client.watch(products()).listen((_) {});
    await settle();
  }

  setUp(() {
    records = EntityStore();
    h = Harness(entities: records);
    source = FakeLiveSource();
    list = FakeSource();
    one = FakeSource();
  });

  group('a response that is older than a live event', () {
    test('does not bring back an old version', () async {
      await begin(versioned);
      await list.succeed(0, [product(1, 'a', 1), product(2, 'b', 1)]);
      final read = h.client.refresh(products());
      await settle();
      await send(1, put(product(1, 'new', 5)));
      await list.succeed(1, [product(1, 'old', 4), product(2, 'b', 1)]);
      expect((await read).first.name, 'new');
      expect(shown()!.map((p) => p.name), ['new', 'b']);
      expect(list.calls, hasLength(2));
    });

    test('does not bring back a removed record', () async {
      await begin(versioned);
      await list.succeed(0, [product(1, 'a', 1), product(2, 'b', 1)]);
      unawaited(h.client.refresh(products()));
      await settle();
      await send(1, removed(1, 5));
      await list.succeed(1, [product(1, 'old', 4), product(2, 'b', 1)]);
      expect(shown()!.map((p) => p.id), [2]);
    });

    test('is loaded again if nobody can tell which is newer', () async {
      await begin(unversioned);
      await list.succeed(0, [product(1, 'a', 0)]);
      unawaited(h.client.refresh(products()));
      await settle();
      await send(1, put(product(1, 'live', 0)));
      await list.succeed(1, [product(1, 'unclear', 0)]);
      expect(shown()!.single.name, 'live');
      expect(list.calls, hasLength(3));
      await list.succeed(2, [product(1, 'server', 0)]);
      expect(shown()!.single.name, 'server');
    });
  });

  test('missing events make watched queries load again', () async {
    await begin(versioned);
    await list.succeed(0, [product(1, 'a', 1)]);
    await send(2, put(product(1, 'c', 3)));
    expect(shown()!.single.name, 'a', reason: 'one is missing');
    await h.advance(const Duration(seconds: 1));
    expect(list.calls, hasLength(2));
    expect(h.hub.peek(feed()).status, LiveStatus.live);
    await list.succeed(1, [product(1, 'c', 3), product(2, 'b', 2)]);
    expect(shown()!.map((p) => p.name), ['c', 'b']);
  });

  test('events faster than any response still show', () async {
    await begin(versioned);
    await list.succeed(0, [product(1, 'v0', 1)]);
    final invalidations = LiveFeed<int>(
      key: QueryKey(const ['notices']),
      source: FakeLiveSource<int>(),
      delivery: LiveDelivery.latest,
      onEvents: (_, _) => h.client.invalidateTags({'products'}),
      reload: (_) => 0,
    );
    h.hub.watch(invalidations).listen((_) {});
    await settle();
    final notices = (invalidations.source as FakeLiveSource<int>).last..ready();
    await settle();
    var answered = 0;
    for (var i = 1; i <= 50; i++) {
      notices.send(LiveEvent(i, id: 'products', position: i));
      await h.advance(tick);
      if (i % 5 == 0) {
        final open = list.calls.lastIndexWhere((call) => !call.isFinished);
        await list.succeed(open, [product(1, 'v$i', i + 1)]);
        answered++;
        expect(shown()!.single.name, 'v$i');
      }
    }
    expect(answered, 10);
    expect(list.calls.length, lessThan(15));
  });

  test('the echo of an own write settles it, and a later one stays', () async {
    await begin(versioned);
    await list.succeed(0, [product(1, 'a', 1, stock: 10)]);
    final answers = <String, Completer<Product>>{};
    final sell = DataMutation<int, Product>(
      send: (amount, context) =>
          (answers[context.operationId] = Completer()).future,
      edits: (amount) => [
        type.patch(
          1,
          (p) => product(1, p.name, p.version, stock: p.stock - amount),
        ),
      ],
      results: (result, _) => [type.put(result)],
    );
    final a = h.client.mutate(sell, 1, operationId: 'A');
    final b = h.client.mutate(sell, 2, operationId: 'B');
    await settle();
    expect(shown()!.single.stock, 7);

    // The server's message about A comes before its answer.
    await send(1, put(product(1, 'a', 2, stock: 9), operation: 'A'));
    expect(shown()!.single.stock, 7, reason: 'A counts once, B still shows');
    answers['A']!.completeError(
      const RejectedFailure(code: 'late refusal'),
      StackTrace.current,
    );
    expect(await a.outcome, isA<MutationRejected<Product>>());
    expect(shown()!.single.stock, 7, reason: 'the server did accept A');

    answers['B']!.complete(product(1, 'a', 3, stock: 7));
    await b.outcome;
    expect(shown()!.single.stock, 7);
    await send(2, put(product(1, 'a', 3, stock: 7), operation: 'B'));
    expect(shown()!.single.stock, 7);
    expect(h.client.peek(products()).pendingWrites, 0);
  });

  test('a refused write is taken back while events go on', () async {
    await begin(versioned);
    await list.succeed(0, [product(1, 'a', 1, stock: 10)]);
    final answer = Completer<Product>();
    final rename = DataMutation<String, Product>(
      send: (_, _) => answer.future,
      edits: (name) => [
        type.patch(1, (p) => product(1, name, p.version, stock: p.stock)),
      ],
    );
    final write = h.client.mutate(rename, 'mine');
    await send(1, put(product(1, 'a', 2, stock: 4)));
    expect(shown()!.single, product(1, 'mine', 2, stock: 4));
    answer.completeError(const RejectedFailure(), StackTrace.current);
    await write.outcome;
    expect(shown()!.single, product(1, 'a', 2, stock: 4));
  });

  test('nothing of the old user reaches the new one', () async {
    await begin(versioned);
    await list.succeed(0, [product(1, 'secret', 1)]);
    source.last.send(LiveEvent(put(product(1, 'secret 2', 2)), position: 1));
    unawaited(h.client.changeScope(bob));
    await h.advance(tick);
    h.client.watch(products()).listen((_) {});
    await settle();
    await list.succeed(1, [product(1, 'public', 1)]);
    expect(shown()!.single.name, 'public');
    expect(one.calls, isEmpty);
  });
}
