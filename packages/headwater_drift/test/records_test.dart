@TestOn('vm')
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

const _alice = DataScope(principal: 'alice');
const _bob = DataScope(principal: 'bob');

/// An app database with a table of names for each user.
final class _AppDatabase extends GeneratedDatabase {
  _AppDatabase() : super(NativeDatabase.memory());

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) => customStatement(
      'CREATE TABLE names (owner TEXT NOT NULL, name TEXT NOT NULL UNIQUE)',
    ),
  );

  Future<void> add(String owner, String name) => customInsert(
    'INSERT INTO names VALUES (?, ?)',
    variables: [Variable(owner), Variable(name)],
  ).then((_) => notifyUpdates({const TableUpdate('names')}));

  Future<List<String>> of(String owner) async {
    final rows = await customSelect(
      'SELECT name FROM names WHERE owner = ? ORDER BY name',
      variables: [Variable(owner)],
    ).get();
    return [for (final row in rows) row.read<String>('name')];
  }

  Future<void> replace(String owner, List<String> names) async {
    await customStatement('DELETE FROM names WHERE owner = ?', [owner]);
    for (final name in names) {
      await add(owner, name);
    }
  }
}

void main() {
  late _AppDatabase database;
  late DataClient client;
  late FakeSource<List<String>> source;
  late DataQuery<List<String>> query;
  late List<DataSnapshot<List<String>>> seen;

  setUp(() {
    database = _AppDatabase();
    client = DataClient(
      scope: _alice,
      config: const ClientConfig(
        defaultPolicy: QueryPolicy(retry: RetryPolicy.none()),
      ),
    );
    source = FakeSource();
    seen = [];
    query = DataQuery(
      key: QueryKey(['names']),
      fetcher: source.fetch,
      owner: DriftRecords(
        database,
        updates: const TableUpdateQuery.onTableName('names'),
        read: (scope) async {
          final names = await database.of(scope.principal);
          return names.isEmpty ? null : names;
        },
        save: (scope, names) => database.replace(scope.principal, names),
      ),
    );
  });
  tearDown(() async {
    await client.close();
    await database.close();
  });

  Future<void> until(bool Function() test) async {
    for (var i = 0; i < 500 && !test(); i++) {
      await pumpEventQueue(times: 1);
    }
    expect(test(), isTrue, reason: 'last: ${seen.lastOrNull?.valueOrNull}');
  }

  test('shows records at once, then what was loaded and saved', () async {
    await database.add('alice', 'local');
    await database.add('bob', 'secret');
    final subscription = client.watch(query).listen(seen.add);
    await until(() => source.calls.isNotEmpty);
    expect(seen.last.valueOrNull, ['local']);
    expect(seen.last.isStale, isTrue);
    expect(seen.last.validatedAt, isNull);
    await source.succeed(0, ['b', 'a']);
    await until(() => seen.last.freshness == Freshness.fresh);
    // In the order the records are read, which proves where it came from.
    expect(seen.last.valueOrNull, ['a', 'b']);
    expect(await database.of('bob'), ['secret']);
    await subscription.cancel();
  });

  test('shows changes the app commits, and no others', () async {
    final loaded = client.fetch(query);
    await until(() => source.calls.isNotEmpty);
    await source.succeed(0, ['a']);
    await loaded;
    final subscription = client.watch(query).listen(seen.add);
    await expectLater(
      database.transaction(() async {
        await database.add('alice', 'undone');
        await pumpEventQueue();
        throw StateError('undo');
      }),
      throwsStateError,
    );
    await database.transaction(() => database.add('alice', 'kept'));
    await until(() => seen.last.valueOrNull?.length == 2);
    expect(seen.last.valueOrNull, ['a', 'kept']);
    expect(seen.map((s) => '${s.valueOrNull}'), isNot(contains('undone')));
    expect(source.calls, hasLength(1));
    await subscription.cancel();
  });

  test('saves all of a value or none of it', () async {
    await database.add('alice', 'old');
    final refresh = expectLater(
      client.refresh(query),
      throwsA(isA<StorageFailure>()),
    );
    await until(() => source.calls.isNotEmpty);
    await source.succeed(0, ['new', 'same', 'same']);
    await refresh;
    expect(await database.of('alice'), ['old']);
    expect(client.peek(query).valueOrNull, ['old']);
  });

  test('an empty result is a value', () async {
    final loaded = client.fetch(query);
    await until(() => source.calls.isNotEmpty);
    await source.succeed(0, []);
    expect(await loaded, isEmpty);
    expect(client.peek(query).hasValue, isTrue);
  });

  test('works when the read starts inside a transaction', () async {
    late Future<List<String>> loaded;
    await database.transaction(() async {
      loaded = client.fetch(query);
    });
    await until(() => source.calls.isNotEmpty);
    await source.succeed(0, ['a']);
    expect(await loaded, ['a']);
  });

  test('nothing is saved for a user after they left', () async {
    unawaited(client.fetch(query).then((_) {}, onError: (_) {}));
    await until(() => source.calls.isNotEmpty);
    final changed = client.changeScope(_bob);
    await changed;
    await database.replace('alice', []);
    await source.succeed(0, ['late']);
    await pumpEventQueue();
    expect(await database.of('alice'), isEmpty);
    expect(await database.of('bob'), isEmpty);
  });
}
