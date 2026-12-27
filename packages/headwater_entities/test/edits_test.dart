import 'package:test/test.dart';

import 'support.dart';

void main() {
  LocalEdit title(String text) =>
      articles.patch('1', (x) => x.copyWith(title: text));
  LocalEdit likes(int count) =>
      articles.patch('1', (x) => x.copyWith(likes: count));

  Future<(Harness, List<DataSnapshot<List<Article>>>)> start({
    int? version,
  }) async {
    final h = Harness();
    final list = h.watch(h.list('one'));
    await settle();
    await h.lists.succeed(0, [Article('1', 'x', version: version)]);
    return (h, list);
  }

  test('an edit shows at once and is marked as pending', () async {
    final (h, list) = await start();
    final write = h.write([title('y')]);
    await settle();
    expect((list.now, list.last.pendingWrites), ('[1:y/0]', 1));
    await h.writes.succeed(0, null);
    expect(await write.outcome, isA<MutationConfirmed<Object?>>());
    expect((list.now, list.last.pendingWrites), ('[1:y/0]', 0));
  });

  test('refusing the first edit keeps the second', () async {
    final (h, list) = await start();
    h
      ..write([title('A')])
      ..write([likes(5)])
      ..write([title('C')]);
    await settle();
    expect(list.now, '[1:C/5]');
    await h.writes.fail(0, const RejectedFailure());
    expect(list.now, '[1:C/5]');
    await h.writes.fail(2, const RejectedFailure());
    expect(list.now, '[1:x/5]');
    await h.writes.succeed(1, null);
    expect((list.now, list.last.pendingWrites), ('[1:x/5]', 0));
  });

  test('answers in the wrong order keep the order of the edits', () async {
    final (h, list) = await start();
    h
      ..write([title('A')])
      ..write([title('B')]);
    await settle();
    await h.writes.succeed(1, null);
    expect(list.now, '[1:B/0]');
    await h.writes.succeed(0, null);
    expect(list.now, '[1:B/0]');
  });

  test("the server's answer replaces the edit", () async {
    final (h, list) = await start(version: 1);
    final seen = list.length;
    h.write([
      title('y'),
    ], results: (result) => [articles.put(result! as Article)]);
    await settle();
    await h.writes.succeed(0, const Article('1', 'Y', version: 2));
    expect(list.now, '[1:Y/0@2]');
    expect(list.skip(seen).map((s) => '${s.valueOrNull}'), [
      '[1:y/0@1]',
      '[1:Y/0@2]',
    ], reason: 'the old title never comes back in between');
  });

  test('its own echo arriving early does not count twice', () async {
    final (h, list) = await start();
    // Adding is not advised, but it makes a repeat visible.
    h.write([
      articles.patch('1', (x) => x.copyWith(likes: x.likes + 1)),
    ], id: 'A');
    h.write([title('B')], id: 'B');
    await settle();
    expect(list.now, '[1:B/1]');
    h.records.commit([
      articles.put(const Article('1', 'x', likes: 1)),
    ], operationId: 'A');
    await settle();
    expect((list.now, list.last.pendingWrites), ('[1:B/1]', 1));
    await h.writes.succeed(0, null);
    expect(list.now, '[1:B/1]');
    await h.writes.fail(1, const RejectedFailure());
    expect(list.now, '[1:x/1]');
  });

  test('a load that began before the answer does not undo the write', () async {
    final (h, list) = await start();
    h.write([title('y')]);
    h.client.refresh(h.list('one')).ignore();
    await settle();
    await h.writes.succeed(0, null);
    await h.lists.succeed(1, [const Article('1', 'x')]);
    expect(list.now, '[1:y/0]');
    expect(h.lists.calls, hasLength(3), reason: 'asks again to be sure');
    await h.lists.succeed(2, [const Article('1', 'y!')]);
    expect(list.now, '[1:y!/0]');
  });

  test(
    'an uncertain edit stays until a new load shows what happened',
    () async {
      final (h, list) = await start();
      final write = h.write([title('y')]);
      await settle();
      await h.writes.fail(0, StateError('lost'));
      expect(await write.outcome, isA<MutationUncertain<Object?>>());
      expect((list.now, list.last.pendingWrites), ('[1:y/0]', 1));
      expect(h.lists.calls, hasLength(2));
      await h.lists.succeed(1, [const Article('1', 'x')]);
      expect((list.now, list.last.pendingWrites), ('[1:x/0]', 0));
    },
  );

  test('a removed article returns if the server refuses', () async {
    final (h, list) = await start();
    h.write([articles.remove('1')]);
    await settle();
    expect(list.now, '[]');
    await h.writes.fail(0, const RejectedFailure());
    expect(list.now, '[1:x/0]');
  });

  test('a detail that is removed while loading fails the read', () async {
    final h = Harness();
    final read = h.client.fetch(h.detail('1'));
    final failed = expectLater(read, throwsA(isA<RejectedFailure>()));
    await settle();
    h.records.commit([articles.remove('1', revision: 3)]);
    await h.details.succeed(0, const Article('1', 'x', version: 2));
    await failed;
  });

  test('an edit that throws sends nothing and shows nothing', () async {
    final (h, list) = await start();
    final events = list.length;
    expect(
      () => h.write([
        title('y'),
        articles.patch('1', (_) => throw StateError('bug')),
      ]),
      throwsStateError,
    );
    await settle();
    expect(list, hasLength(events));
    expect(h.writes.calls, isEmpty);
    expect(h.client.stats.mutations, 0);
  });

  test('an unusable answer keeps the edit, because the write worked', () async {
    final (h, list) = await start();
    h.write([title('y')], results: (_) => throw StateError('bug'));
    await settle();
    await h.writes.succeed(0, null);
    expect((list.now, list.last.pendingWrites), ('[1:y/0]', 0));
  });

  test('a cancelled write takes its edit back', () async {
    final h = Harness();
    final list = h.watch(h.list('one'));
    await settle();
    await h.lists.succeed(0, [const Article('1', 'x')]);
    for (var i = 0; i < 4; i++) {
      h.write([]);
    }
    final write = h.write([title('y')]);
    await settle();
    expect(list.now, '[1:y/0]');
    expect(write.cancel(), isTrue);
    await settle();
    expect(list.now, '[1:x/0]');
  });

  test('an edit of the list and of its records work together', () async {
    final (h, list) = await start();
    h.write([
      title('y'),
      QueryEdit(h.list('one'), (l) => [...l, const Article('2', 'new')]),
    ]);
    await settle();
    expect((list.now, list.last.pendingWrites), ('[1:y/0, 2:new/0]', 1));
    await h.writes.succeed(0, null);
    expect(list.now, '[1:y/0, 2:new/0]');
    await h.lists.succeed(1, [
      const Article('1', 'y'),
      const Article('2', 'saved'),
    ]);
    expect(list.now, '[1:y/0, 2:saved/0]');
  });
}
