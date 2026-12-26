/// A test suite that every `CacheStore` for headwater should pass.
library;

import 'dart:async';

import 'package:headwater_core/headwater_core.dart';
import 'package:test/test.dart';

/// Defines the suite. Call it from `main` in a test file.
///
/// [open] must return an empty store. Close what it uses with `addTearDown`.
void testCacheStore(FutureOr<CacheStore> Function() open) {
  group('cache store', () {
    const alice = DataScope(tenant: 't', principal: 'alice');
    const bob = DataScope(tenant: 't', principal: 'bob');
    final time = DateTime.utc(2026, 1, 2, 3, 4, 5, 6, 7);
    late CacheStore store;
    setUp(() async => store = await open());

    StoredValue value(
      String data, {
      Set<String> tags = const {},
      DateTime? expiresAt,
    }) => StoredValue(
      data: data,
      schema: 'text',
      version: 1,
      validatedAt: time,
      expiresAt: expiresAt ?? time.add(const Duration(days: 1)),
      tags: tags,
    );
    Future<String?> data(DataScope scope, List<Object?> key) async =>
        (await store.read(scope, QueryKey(key)))?.data;
    Future<bool?> isInvalidated(List<Object?> key) async =>
        (await store.read(alice, QueryKey(key)))?.invalidated;

    test('returns every field that was saved', () async {
      final key = QueryKey(['a', "it's", 'မြန်မာ', null]);
      await store.write(
        alice,
        key,
        StoredValue(
          data: '{"text":"ကော်ဖီ \u0000 \'quoted\'"}',
          schema: 'product',
          version: 7,
          validatedAt: time,
          expiresAt: time.add(const Duration(hours: 5)),
          info: const ResponseInfo(
            validators: Validators(etag: 'W/"1"', lastModified: 'yesterday'),
            freshFor: Duration(seconds: 9),
            mustRevalidate: true,
          ),
          tags: const {'one', '%', "t'wo"},
          invalidated: true,
        ),
      );
      final read = (await store.read(alice, key))!;
      expect(read.data, '{"text":"ကော်ဖီ \u0000 \'quoted\'"}');
      expect([read.schema, read.version], ['product', 7]);
      expect(read.validatedAt.isAtSameMomentAs(time), isTrue);
      expect(read.validatedAt.isUtc, isTrue);
      expect(read.expiresAt, time.add(const Duration(hours: 5)));
      expect(read.info.validators?.etag, 'W/"1"');
      expect(read.info.validators?.lastModified, 'yesterday');
      expect(read.info.freshFor, const Duration(seconds: 9));
      expect(read.info.mustRevalidate, isTrue);
      expect(read.tags, {'one', '%', "t'wo"});
      expect(read.invalidated, isTrue);
    });

    test('replaces a value and its tags', () async {
      await store.write(alice, QueryKey(['a']), value('1', tags: {'old'}));
      await store.write(alice, QueryKey(['a']), value('2', tags: {'new'}));
      expect(await data(alice, ['a']), '2');
      await store.remove(alice, const TagSelection({'old'}));
      expect(await data(alice, ['a']), '2');
      await store.remove(alice, const TagSelection({'new'}));
      expect(await data(alice, ['a']), isNull);
    });

    test('never mixes scopes', () async {
      await store.write(alice, QueryKey(['a']), value('alice', tags: {'t'}));
      expect(await data(bob, ['a']), isNull);
      await store.write(bob, QueryKey(['a']), value('bob', tags: {'t'}));
      await store.invalidate(bob, const TagSelection({'t'}));
      expect(await isInvalidated(['a']), isFalse);
      await store.remove(bob, KeySelection(QueryKey(['a'])));
      expect(await data(alice, ['a']), 'alice');
      await store.write(bob, QueryKey(['a']), value('bob', tags: {'t'}));
      await store.clear(alice);
      expect(await data(alice, ['a']), isNull);
      expect(await data(bob, ['a']), 'bob');
      // Moving a character between fields must not give the same scope.
      const shifted = DataScope(tenant: 'tb', principal: 'ob');
      expect(await data(shifted, ['a']), isNull);
    });

    test('selects by exact key and by the start of a key', () async {
      final keys = <List<Object?>>[
        ['a'],
        ['a', 1],
        ['a', 1, 'x'],
        ['a', 10],
        ['ab'],
        ['A', 1],
        ['a%', 1],
        ['a_', 1],
      ];
      for (final key in keys) {
        await store.write(alice, QueryKey(key), value('$key'));
      }
      Future<List<String>> marked() async => [
        for (final key in keys)
          if ((await isInvalidated(key))!) '$key',
      ];
      await store.invalidate(alice, KeySelection(QueryKey(['a'])));
      expect(await marked(), ['[a]']);
      await store.invalidate(
        alice,
        KeySelection(QueryKey(['a', 1]), exact: false),
      );
      expect(await marked(), ['[a]', '[a, 1]', '[a, 1, x]']);
      await store.remove(alice, KeySelection(QueryKey(['a']), exact: false));
      expect(
        [
          for (final key in keys)
            if (await data(alice, key) != null) '$key',
        ],
        ['[ab]', '[A, 1]', '[a%, 1]', '[a_, 1]'],
      );
    });

    test('selects by any of several tags', () async {
      await store.write(alice, QueryKey([1]), value('1', tags: {'a', 'b'}));
      await store.write(alice, QueryKey([2]), value('2', tags: {'c'}));
      await store.write(alice, QueryKey([3]), value('3', tags: {'ab'}));
      await store.invalidate(alice, const TagSelection({'b', 'c', "'"}));
      expect(
        [
          for (final key in [1, 2, 3]) await isInvalidated([key]),
        ],
        [true, true, false],
      );
      await store.remove(alice, const TagSelection({}));
      expect(await data(alice, [1]), '1');
    });

    test('removes expired values of every scope', () async {
      await store.write(alice, QueryKey(['new']), value('new'));
      await store.write(
        alice,
        QueryKey(['old']),
        value('old', expiresAt: time),
      );
      await store.write(bob, QueryKey(['old']), value('old', expiresAt: time));
      await store.prune(time);
      expect(await data(alice, ['new']), 'new');
      expect(await data(alice, ['old']), isNull);
      expect(await data(bob, ['old']), isNull);
    });
  });
}
