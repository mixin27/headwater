import 'package:test/test.dart';

import 'support.dart';

Article a(String id, String title, {int? v, int likes = 0, Author? by}) =>
    Article(id, title, version: v, likes: likes, author: by);

final codec = JsonValueCodec<List<Article>>(
  schema: 'articles',
  toJson: (list) => [
    for (final x in list) [x.id, x.title],
  ],
  fromJson: (json) => [
    for (final x in json! as List)
      Article((x as List)[0] as String, x[1] as String),
  ],
);

void main() {
  group('sharing', () {
    test('a detail changes every list that contains it', () async {
      final h = Harness();
      final one = h.watch(h.list('one'));
      final two = h.watch(h.list('two'));
      await settle();
      await h.lists.succeed(0, [a('1', 'old'), a('2', 'x')]);
      await h.lists.succeed(1, [a('1', 'old')]);
      final detail = h.watch(h.detail('1'));
      await settle();
      await h.details.succeed(0, a('1', 'new'));
      expect(one.now, '[1:new/0, 2:x/0]');
      expect(two.now, '[1:new/0]');
      expect(detail.now, '1:new/0');
    });

    test('an author is shared by its articles', () async {
      final h = Harness();
      final list = h.watch(h.list('one'));
      await settle();
      const old = (id: 'a', name: 'Ann', version: 1);
      await h.lists.succeed(0, [a('1', 'x', by: old), a('2', 'y', by: old)]);
      h.records.commit([authors.put((id: 'a', name: 'Anna', version: 2))]);
      await settle();
      expect(list.now, '[1:x/0 by Anna, 2:y/0 by Anna]');
      expect(h.records.get(authors, 'a')?.name, 'Anna');
    });

    test('unchanged records and lists stay the same objects', () async {
      final h = Harness();
      final list = h.watch(h.list('one'));
      await settle();
      await h.lists.succeed(0, [for (var i = 0; i < 600; i++) a('$i', 't')]);
      final before = list.last.valueOrNull!;
      final events = list.length;
      h.records.commit([articles.put(a('5', 't'))]);
      await settle();
      expect(list, hasLength(events), reason: 'nothing changed');
      h.records.commit([articles.patch('5', (x) => x.copyWith(title: 'n'))]);
      await settle();
      final after = list.last.valueOrNull!;
      expect(after[5].title, 'n');
      expect(before[5].title, 't', reason: 'old snapshots do not change');
      for (var i = 0; i < 600; i++) {
        if (i != 5) expect(after[i], same(before[i]));
      }
      expect(() => after[0] = after[1], throwsUnsupportedError);
    });

    test('several changes arrive together', () async {
      final h = Harness();
      final list = h.watch(h.list('one'));
      await settle();
      await h.lists.succeed(0, [a('1', 'x'), a('2', 'x'), a('3', 'x')]);
      final events = list.length;
      final complete = h.records.commit([
        articles.patch('1', (x) => x.copyWith(title: 'y')),
        articles.put(a('2', 'y')),
        articles.remove('3'),
        articles.patch('nobody', (x) => x),
      ]);
      await settle();
      expect(complete, isFalse);
      expect(list, hasLength(events + 1));
      expect(list.now, '[1:y/0, 2:y/0]');
    });

    test('a record that appears twice changes in both places', () async {
      final h = Harness();
      final list = h.watch(h.list('one'));
      await settle();
      await h.lists.succeed(0, [a('1', 'x'), a('2', 'x'), a('1', 'x')]);
      h.records.commit([articles.put(a('1', 'y'))]);
      await settle();
      expect(list.now, '[1:y/0, 2:x/0, 1:y/0]');
    });

    test('merge keeps what a list leaves out', () async {
      final h = Harness();
      final type = EntityType<Map<String, Object?>>(
        'map',
        id: (map) => map['id']!,
        merge: (current, newer) => {...current, ...newer},
      );
      final source = FakeSource<List<Map<String, Object?>>>();
      final query = DataQuery(
        key: QueryKey(['maps']),
        fetcher: source.fetch,
        entities: type.list,
      );
      final seen = h.watch(query);
      await settle();
      await source.succeed(0, [
        {'id': 1, 'body': 'long', 'note': 'n'},
      ]);
      h.client.refresh(query).ignore();
      await settle();
      await source.succeed(1, [
        {'id': 1, 'note': null},
      ]);
      expect(seen.last.valueOrNull!.single, {
        'id': 1,
        'body': 'long',
        'note': null,
      });
    });
  });

  group('which version wins', () {
    for (final versioned in [true, false]) {
      final name = versioned ? 'with revisions' : 'without revisions';
      int? v(int version) => versioned ? version : null;

      test('$name, a live change beats an older response', () async {
        final h = Harness();
        final list = h.watch(h.list('one'));
        await settle();
        await h.lists.succeed(0, [a('1', 'ten', v: v(10)), a('2', 'x')]);
        h.client.refresh(h.list('one')).ignore();
        await settle();
        h.records.commit([articles.put(a('1', 'twelve', v: v(12)))]);
        await h.lists.succeed(1, [a('1', 'eleven', v: v(11)), a('2', 'y')]);
        expect(list.now, contains('twelve'));
        expect(list.now, contains('2:y'), reason: 'the rest is newer');
        // Only a comparison can prove that nothing was missed.
        expect(h.lists.calls, hasLength(versioned ? 2 : 3));
        if (!versioned) await h.lists.succeed(2, [a('1', 'now')]);
      });

      test('$name, a removal beats an older response', () async {
        final h = Harness();
        final list = h.watch(h.list('one'));
        await settle();
        await h.lists.succeed(0, [a('1', 'x', v: v(10)), a('2', 'x')]);
        h.client.refresh(h.list('one')).ignore();
        await settle();
        h.records.commit([articles.remove('1', revision: v(13))]);
        await h.lists.succeed(1, [a('1', 'late', v: v(12)), a('2', 'x')]);
        expect(list.now, '[2:x/0]');
        if (versioned) {
          h.records.commit([articles.put(a('1', 'late', v: v(12)))]);
          await settle();
          expect(list.now, '[2:x/0]');
          h.records.commit([articles.put(a('1', 'back', v: v(14)))]);
          await settle();
          expect(list.now, '[1:back/0@14, 2:x/0]');
        }
      });

      test(
        '$name, a change to a record that is still loading counts',
        () async {
          final h = Harness();
          final list = h.watch(h.list('one'));
          await settle();
          h.records.commit([articles.put(a('1', 'live', v: v(5)))]);
          expect(h.records.length, 1, reason: 'kept for the running request');
          await h.lists.succeed(0, [a('1', 'late', v: v(4))]);
          expect(list.now, startsWith('[1:live'));
        },
      );
    }

    test('without revisions the request that started later wins', () async {
      final h = Harness();
      final one = h.watch(h.list('one'));
      await settle();
      final two = h.watch(h.list('two'));
      await settle();
      await h.lists.succeed(1, [a('1', 'second')]);
      await h.lists.succeed(0, [a('1', 'first')]);
      expect(one.now, '[1:second/0]');
      expect(two.now, '[1:second/0]');
      expect(h.lists.calls, hasLength(2));
    });

    test('a patch while loading asks once more, but not forever', () async {
      final h = Harness();
      final list = h.watch(h.list('one'));
      await settle();
      for (var i = 0; i < 2; i++) {
        h.records.commit([articles.patch('1', (x) => x.copyWith(likes: 9))]);
        await h.lists.succeed(i, [a('1', 'x')]);
      }
      expect(h.lists.calls, hasLength(2));
      expect(list.last.isStale, isTrue);
      expect(list.now, '[1:x/9]');
    });

    test(
      'a record that cannot be read fails the load, and changes nothing',
      () async {
        final h = Harness();
        final type = EntityType<int>(
          'number',
          id: (n) => n == 0 ? throw StateError('bad') : n,
        );
        final source = FakeSource<List<int>>();
        final seen = h.watch(
          DataQuery(
            key: QueryKey(['n']),
            fetcher: source.fetch,
            entities: type.list,
          ),
        );
        await settle();
        await source.succeed(0, [1, 0]);
        expect(seen.last.failure, isA<DataFormatFailure>());
        expect(h.records.length, 0);
      },
    );
  });

  group('what stays in memory', () {
    test('records go with the last query that uses them', () async {
      final h = Harness();
      const by = (id: 'a', name: 'Ann', version: null);
      final one = h.client.watch(h.list('one')).listen((_) {});
      final two = h.client.watch(h.list('two')).listen((_) {});
      await settle();
      await h.lists.succeed(0, [a('1', 'x', by: by), a('2', 'x')]);
      await h.lists.succeed(1, [a('1', 'x', by: by)]);
      expect(h.records.length, 3);
      await one.cancel();
      h.client.evict(h.list('one').key);
      expect(h.records.length, 2);
      await two.cancel();
      h.clock.advance(const Duration(minutes: 5));
      expect(h.records.length, 0);
    });

    test('changes to records nobody uses are not kept', () {
      final h = Harness();
      h.records.commit([articles.put(a('1', 'x')), articles.remove('2')]);
      expect(h.records.length, 0);
    });

    test('removals are forgotten once no older request runs', () async {
      final h = Harness();
      h.client.start(h.list('one'));
      await settle();
      h.records.commit([articles.remove('9')]);
      expect(h.records.length, 1);
      await h.lists.succeed(0, [a('1', 'x')]);
      expect(h.records.length, 1);
      expect(h.records.get(articles, '1')?.title, 'x');
    });
  });

  group('scopes', () {
    test('another user sees none of it', () async {
      final h = Harness();
      final list = h.watch(h.list('one'));
      final names = <Article?>[];
      var ended = false;
      h.records
          .watch(articles, '1')
          .listen(names.add, onDone: () => ended = true);
      await settle();
      await h.lists.succeed(0, [a('1', 'secret')]);
      final write = h.write([
        articles.patch('1', (x) => x.copyWith(title: 'draft')),
      ]);
      await settle();
      expect(names.last?.title, 'draft');
      await h.client.changeScope(bob);
      await settle();
      expect((names.last, ended), (null, true));
      expect(list.last.failure, isA<ScopeChangedFailure>());
      expect(h.records.get(articles, '1'), isNull);
      expect(h.records.length, 0);
      expect(await write.outcome, isA<MutationUncertain<Object?>>());
      await h.writes.succeed(0, null);
      expect(h.records.length, 0);
    });

    test('kept values come back, without their old listeners', () async {
      final h = Harness();
      final read = h.client.fetch(h.list('one'));
      await settle();
      await h.lists.succeed(0, [a('1', 'mine')]);
      await read;
      await h.client.changeScope(bob, purge: false);
      expect(h.records.get(articles, '1'), isNull);
      await h.client.changeScope(alice);
      expect(h.records.get(articles, '1')?.title, 'mine');
    });

    test('a store serves one client', () {
      final h = Harness();
      expect(
        () => DataClient(config: ClientConfig(entities: h.records)),
        throwsA(isA<ConfigurationFailure>()),
      );
      expect(() => DataClient().peek(h.list('one')), returnsNormally);
    });

    test('a query with entities needs a store', () {
      expect(
        DataClient().fetch(Harness().list('one')),
        throwsA(isA<ConfigurationFailure>()),
      );
    });
  });

  test('an index follows changes', () async {
    final h = Harness();
    final byTitle = EntityIndex(articles, (Article article) => article.title);
    h.client.start(h.list('one'));
    await settle();
    await h.lists.succeed(0, [a('1', 'x'), a('2', 'y'), a('3', 'x')]);
    final seen = <String>[];
    final subscription = h.records
        .watchIndex(byTitle, 'x')
        .listen((found) => seen.add('$found'));
    await settle();
    h.records.commit([
      articles.patch('1', (x) => x.copyWith(title: 'y')),
      articles.patch('2', (x) => x.copyWith(likes: 1)),
    ]);
    await settle();
    expect(h.records.lookup(byTitle, 'y'), hasLength(2));
    h.records.commit([articles.remove('3')]);
    await settle();
    expect(seen, ['[1:x/0, 3:x/0]', '[3:x/0]', '[]']);
    await subscription.cancel();
  });

  test('changed records are saved too, after a moment', () async {
    final store = MemoryCacheStore();
    final h = Harness(store: store);
    final list = h.list('one', codec: codec);
    h.client.start(list);
    await settle();
    await h.lists.succeed(0, [a('1', 'old')]);
    final edit = h.write(
      [articles.patch('1', (x) => x.copyWith(title: 'new'))],
      results: (_) => [
        articles.put(a('1', 'new')),
        QueryEdit(list, (items) => [...items, a('2', 'added')]),
      ],
    );
    await settle();
    String saved() => store.peek(alice, list.key)!.data;
    h.clock.advance(const Duration(seconds: 1));
    await settle();
    expect(saved(), '[["1","old"]]', reason: 'not confirmed yet');
    await h.writes.succeed(0, null);
    await edit.outcome;
    expect(saved(), '[["1","old"]]');
    h.clock.advance(const Duration(seconds: 1));
    await settle();
    expect(saved(), '[["1","new"],["2","added"]]');

    // What is not saved yet is saved when the client closes.
    h.records.commit([articles.put(a('1', 'last'))]);
    await h.client.close();
    expect(saved(), '[["1","last"],["2","added"]]');
  });

  test('evicted and signed-out values are not saved again', () async {
    final store = MemoryCacheStore();
    final h = Harness(store: store);
    final list = h.list('one', codec: codec);
    for (final (i, forget) in [
      () => h.client.evict(list.key),
      () => h.client.changeScope(bob).ignore(),
    ].indexed) {
      h.client.start(list);
      await settle();
      await h.lists.succeed(i, [a('1', 'x')]);
      h.records.commit([articles.put(a('1', 'y'))]);
      forget();
      h.clock.advance(const Duration(minutes: 9));
      await settle();
      expect(store.peek(alice, list.key), isNull);
    }
  });

  test('saved lists come back, and the newest saved record wins', () async {
    final store = MemoryCacheStore();
    final clock = FakeClock();
    final h = Harness(store: store, clock: clock);
    h.client.start(h.list('one', codec: codec));
    await settle();
    await h.lists.succeed(0, [a('1', 'old')]);
    clock.advance(const Duration(seconds: 1));
    h.client.start(h.list('two', codec: codec));
    await settle();
    await h.lists.succeed(1, [a('1', 'new')]);
    final edit = h.write([articles.patch('1', (x) => x.copyWith(title: '?'))]);
    await settle();
    await h.client.close();
    await edit.outcome;

    final next = Harness(store: store, clock: clock);
    final two = next.watch(next.list('two', codec: codec));
    final one = next.watch(next.list('one', codec: codec));
    await settle();
    expect(one.now, '[1:new/0]', reason: 'and not the unconfirmed edit');
    expect(two.now, '[1:new/0]');
    expect(one.last.isStale, isTrue, reason: 'its copy was outdated');
  });
}
