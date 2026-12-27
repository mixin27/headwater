import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late FakeSource<int> source;
  late FakeSource<int> writes;
  late DataQuery<int> stock;
  setUp(() {
    source = FakeSource();
    writes = FakeSource();
    stock = query(source, policy: const QueryPolicy(retry: RetryPolicy.none()));
  });

  MutationHandle<int> write(
    Harness h,
    int Function(int value) edit, {
    bool usesAnswer = false,
  }) => h.client.mutate(
    DataMutation<void, int>(
      send: (_, context) => writes.fetch(
        QueryContext(scope: context.scope, cancelSignal: context.cancelSignal),
      ),
      edits: (_) => [QueryEdit(stock, edit)],
      results: usesAnswer
          ? (answer, _) => [QueryEdit(stock, (_) => answer)]
          : null,
      retry: const RetryPolicy.none(),
    ),
    null,
  );

  test('confirmed, it stays while the query loads again', () async {
    final h = Harness();
    final seen = <DataSnapshot<int>>[];
    h.client.watch(stock).listen(seen.add);
    await settle();
    await source.succeed(0, 10);
    write(h, (_) => 9);
    await settle();
    expect((seen.last.valueOrNull, seen.last.pendingWrites), (9, 1));
    expect(await h.client.fetch(stock), 9);
    await writes.succeed(0, 0);
    expect((seen.last.valueOrNull, seen.last.pendingWrites), (9, 0));
    expect(source.calls, hasLength(2));
    await source.succeed(1, 8);
    expect(seen.map((s) => s.valueOrNull), [null, 10, 9, 9, 9, 8]);
  });

  test("the server's answer needs no new load", () async {
    final h = Harness();
    await h.load(source, stock, 10);
    write(h, (_) => 9, usesAnswer: true);
    await settle();
    await writes.succeed(0, 7);
    expect(h.client.peek(stock).valueOrNull, 7);
    expect(h.client.peek(stock).isStale, isFalse);
    expect(source.calls, hasLength(1));
  });

  test('an older response cannot replace the answer', () async {
    final h = Harness();
    await h.load(source, stock, 10);
    final read = h.client.refresh(stock);
    write(h, (_) => 9, usesAnswer: true);
    await settle();
    await writes.succeed(0, 9);
    await source.succeed(1, 10);
    expect(h.client.peek(stock).valueOrNull, 9);
    await source.succeed(2, 8);
    expect(await read, 8);
  });

  test('refusing the first keeps the second', () async {
    final h = Harness();
    await h.load(source, stock, 10);
    write(h, (value) => value - 1);
    write(h, (value) => value - 5);
    await settle();
    expect(h.client.peek(stock).valueOrNull, 4);
    await writes.fail(0, const RejectedFailure());
    expect(h.client.peek(stock).valueOrNull, 5);
  });

  test('a load meanwhile becomes the new base', () async {
    final h = Harness();
    await h.load(source, stock, 10);
    write(h, (value) => value - 1);
    await h.load(source, stock, 20);
    expect(h.client.peek(stock).valueOrNull, 19);
    await writes.fail(0, const RejectedFailure());
    expect(h.client.peek(stock).valueOrNull, 20);
  });

  test('an uncertain one stays until the next load', () async {
    final h = Harness();
    await h.load(source, stock, 10);
    write(h, (_) => 9);
    await settle();
    await writes.fail(0, StateError('lost'));
    expect(h.client.peek(stock).valueOrNull, 9);
    expect(h.client.peek(stock).pendingWrites, 1);
    await h.load(source, stock, 10);
    expect(h.client.peek(stock).valueOrNull, 10);
    expect(h.client.peek(stock).pendingWrites, 0);
  });

  test('it waits for a value that is not loaded yet', () async {
    final h = Harness();
    write(h, (_) => 9);
    await settle();
    expect(h.client.peek(stock).hasValue, isFalse);
    await h.load(source, stock, 10);
    expect(h.client.peek(stock).valueOrNull, 9);
  });

  test('only confirmed data is saved', () async {
    final store = MemoryCacheStore();
    final h = Harness(store: store);
    stock = query(
      source,
      codec: JsonValueCodec(
        schema: 'n',
        toJson: (n) => n,
        fromJson: (json) => json! as int,
      ),
    );
    await h.load(source, stock, 10);
    write(h, (_) => 9, usesAnswer: true);
    await settle();
    expect(store.peek(alice, stock.key)?.data, '10');
    await writes.succeed(0, 8);
    expect(store.peek(alice, stock.key)?.data, '8');
  });

  test('a confirmed one is saved without an answer or a new load', () async {
    final store = MemoryCacheStore();
    final h = Harness(store: store);
    stock = query(
      source,
      codec: JsonValueCodec(
        schema: 'n',
        toJson: (n) => n,
        fromJson: (json) => json! as int,
      ),
    );
    await h.load(source, stock, 10);
    write(h, (_) => 9);
    await settle();
    await writes.succeed(0, 0);
    h.clock.advance(const Duration(seconds: 1));
    await settle();
    expect(store.peek(alice, stock.key)?.data, '9');
  });

  test('one that throws sends nothing and shows nothing', () async {
    final h = Harness();
    await h.load(source, stock, 10);
    expect(() => write(h, (_) => throw StateError('bug')), throwsStateError);
    await settle();
    expect(writes.calls, isEmpty);
    expect(h.client.peek(stock).pendingWrites, 0);
    expect(h.client.stats.mutations, 0);
  });

  test('changing scope drops it', () async {
    final h = Harness();
    await h.load(source, stock, 10);
    write(h, (_) => 9);
    await settle();
    await h.client.changeScope(bob, purge: false);
    await h.load(source, stock, 1);
    expect(h.client.peek(stock).valueOrNull, 1);
    await h.client.changeScope(alice);
    expect(h.client.peek(stock).valueOrNull, 9, reason: 'it was being sent');
    expect(h.client.peek(stock).pendingWrites, 1);
    expect(h.client.peek(stock).isStale, isTrue);
  });
}
