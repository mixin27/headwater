@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:headwater_testing/store_contract.dart';
import 'package:test/test.dart';

const _scope = DataScope(principal: 'alice');
final _key = QueryKey(['item']);

StoredValue _value(String data, [int minute = 0]) => StoredValue(
  data: data,
  schema: 'text',
  version: 1,
  validatedAt: DateTime.utc(2026, 1, 1, 0, minute),
  expiresAt: DateTime.utc(2027),
  tags: const {'t'},
);

/// Reports the first statement or commit that fails.
final class _Failures extends QueryInterceptor {
  final Completer<Object> first = Completer();

  Future<R> _watch<R>(Future<R> work) async {
    try {
      return await work;
    } on Object catch (error) {
      if (!first.isCompleted) first.complete(error);
      rethrow;
    }
  }

  @override
  Future<bool> ensureOpen(QueryExecutor executor, QueryExecutorUser user) =>
      _watch(super.ensureOpen(executor, user));

  @override
  Future<void> commitTransaction(TransactionExecutor inner) =>
      _watch(super.commitTransaction(inner));

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _watch(super.runCustom(executor, statement, args));

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _watch(super.runSelect(executor, statement, args));
}

void main() {
  late Directory folder;
  late File file;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('headwater_drift');
    file = File('${folder.path}/app.db');
  });
  tearDown(() => folder.deleteSync(recursive: true));

  HeadwaterDatabase open({bool background = false}) {
    final database = HeadwaterDatabase(
      background
          ? NativeDatabase.createInBackground(file)
          : NativeDatabase(file),
    );
    addTearDown(database.close);
    return database;
  }

  group('in a file', () => testCacheStore(() => DriftCacheStore(open())));
  group('in a background isolate', () {
    testCacheStore(() => DriftCacheStore(open(background: true)));
  });

  test('keeps values after the database is reopened', () async {
    final first = open();
    await DriftCacheStore(first).write(_scope, _key, _value('saved'));
    await first.close();
    final read = await DriftCacheStore(open()).read(_scope, _key);
    expect(read?.data, 'saved');
  });

  test('keeps only the values confirmed last', () async {
    final store = DriftCacheStore(open(), maxEntries: 2);
    for (final minute in [3, 1, 2]) {
      await store.write(_scope, QueryKey([minute]), _value('$minute', minute));
    }
    await store.prune(DateTime.utc(2026));
    expect(await store.read(_scope, QueryKey([1])), isNull);
    expect(await store.read(_scope, QueryKey([2])), isNotNull);
    expect(await store.read(_scope, QueryKey([3])), isNotNull);
    final tags = await store.database
        .customSelect('SELECT * FROM headwater_cache_tags')
        .get();
    expect(tags, hasLength(2));
  });

  test('starts again when another version made the tables', () async {
    final first = open();
    await DriftCacheStore(first).write(_scope, _key, _value('old'));
    await first.customStatement('CREATE TABLE mine (id INTEGER)');
    await first.customStatement('INSERT INTO mine VALUES (1)');
    await first.customStatement('UPDATE headwater_meta SET value = 99');
    await first.customStatement('ALTER TABLE headwater_cache DROP COLUMN etag');
    await first.close();

    final second = open();
    final store = DriftCacheStore(second);
    expect(await store.read(_scope, _key), isNull);
    await store.write(_scope, _key, _value('new'));
    expect((await store.read(_scope, _key))?.data, 'new');
    expect(await second.customSelect('SELECT * FROM mine').get(), hasLength(1));
  });

  test('is not affected by a transaction of the app', () async {
    final database = open();
    await database.customStatement('CREATE TABLE mine (id INTEGER)');
    final store = DriftCacheStore(database);
    late Future<void> write;
    await expectLater(
      database.transaction(() async {
        await database.customStatement('INSERT INTO mine VALUES (1)');
        // The first use, which also creates the tables.
        write = store.write(_scope, _key, _value('saved'));
        throw StateError('undo');
      }),
      throwsStateError,
    );
    await write;
    expect(await database.customSelect('SELECT * FROM mine').get(), isEmpty);
    expect((await store.read(_scope, _key))?.data, 'saved');
  });

  test('works again after creating its tables failed', () async {
    final database = open();
    final store = DriftCacheStore(database);
    await database.customStatement('PRAGMA query_only = ON');
    await expectLater(store.read(_scope, _key), throwsA(anything));
    await database.customStatement('PRAGMA query_only = OFF');
    await store.write(_scope, _key, _value('saved'));
    expect((await store.read(_scope, _key))?.data, 'saved');
  });

  group('waits while another connection', () {
    late HeadwaterDatabase other;
    late DriftCacheStore store;
    late _Failures failures;

    setUp(() async {
      other = open();
      await other.customSelect('SELECT 1').get();
      failures = _Failures();
      final database = HeadwaterDatabase(
        NativeDatabase(file).interceptWith(failures),
      );
      addTearDown(database.close);
      await database.customSelect('SELECT 1').get();
      store = DriftCacheStore(database, maxEntries: 1);
    });

    /// Frees the database only after [action] was refused once.
    Future<R> whileHeld<R>(String begin, Future<R> Function() action) async {
      await other.customStatement(begin);
      await other.customSelect('SELECT * FROM sqlite_master').get();
      final result = action();
      final error = await Future.any([
        failures.first.future,
        result.then<Object>((_) => 'not refused'),
      ]);
      expect('$error', contains('database is locked'));
      await other.customStatement('COMMIT');
      return result;
    }

    test('writes, at the first use', () async {
      await whileHeld(
        'BEGIN EXCLUSIVE',
        () => store.write(_scope, _key, _value('saved')),
      );
      expect((await store.read(_scope, _key))?.data, 'saved');
    });

    test('writes, for a read', () async {
      await store.write(_scope, _key, _value('saved'));
      final read = await whileHeld(
        'BEGIN EXCLUSIVE',
        () => store.read(_scope, _key),
      );
      expect(read?.data, 'saved');
    });

    final changes = <String, (Future<void> Function(), String?)>{
      'write': (() => store.write(_scope, _key, _value('new', 1)), 'new false'),
      'invalidate': (
        () => store.invalidate(_scope, KeySelection(_key)),
        'old true',
      ),
      'remove': (() => store.remove(_scope, KeySelection(_key)), null),
      'clear': (() => store.clear(_scope), null),
      'prune': (() => store.prune(DateTime.utc(2030)), null),
    };
    for (final MapEntry(key: name, value: (change, expected))
        in changes.entries) {
      test('reads, for $name', () async {
        await store.write(_scope, _key, _value('old'));
        await whileHeld('BEGIN', change);
        final read = await store.read(_scope, _key);
        expect(
          read == null ? null : '${read.data} ${read.invalidated}',
          expected,
        );
      });
    }
  });

  group('with a client', () {
    DataClient connect(HeadwaterDatabase database, FakeClock clock) =>
        DataClient(
          scope: _scope,
          config: ClientConfig(
            clock: clock,
            store: DriftCacheStore(database),
            defaultPolicy: const QueryPolicy(retry: RetryPolicy.none()),
          ),
        );
    DataQuery<List<String>> names(FutureOr<List<String>> Function() load) =>
        DataQuery(
          key: QueryKey(['names']),
          fetcher: (_) => load(),
          codec: JsonValueCodec(
            schema: 'names',
            toJson: (names) => names,
            fromJson: (json) => (json! as List<Object?>).cast(),
          ),
        );
    const offline = TransportFailure(TransportProblem.offline);

    test('shows saved data after a restart without a connection', () async {
      final clock = FakeClock();
      final database = open();
      final first = connect(database, clock);
      await first.fetch(names(() => ['ann', 'ကို']));
      await first.close();
      await database.close();

      clock.advance(const Duration(hours: 1));
      final second = connect(open(), clock);
      final seen = <DataSnapshot<List<String>>>[];
      final subscription = second
          .watch(names(() => throw offline))
          .listen(seen.add);
      while (seen.isEmpty || seen.last.failure == null) {
        await pumpEventQueue(times: 1);
      }
      expect(seen.last.valueOrNull, ['ann', 'ကို']);
      expect(seen.last.isStale, isTrue);
      expect(seen.last.failure, offline);
      expect(seen.last.validatedAt, DateTime.utc(2026));
      await subscription.cancel();
      await second.close();
    });

    test('a process that is killed leaves a usable file', () async {
      final process = await Process.start(Platform.resolvedExecutable, [
        'test/support/crash.dart',
        file.path,
      ]);
      final id = int.parse(await process.stdout.transform(utf8.decoder).first);
      await Future<void>.delayed(const Duration(milliseconds: 37));
      // On Windows, `dart` can run the program in a process of its own.
      Process.killPid(id, ProcessSignal.sigkill);
      await process.exitCode;
      final database = open();
      final check = await database.customSelect('PRAGMA integrity_check').get();
      expect(check.single.data.values.single, 'ok');
      final stored = await DriftCacheStore(
        database,
      ).read(const DataScope(), QueryKey(['number']));
      expect(int.parse(stored!.data), greaterThanOrEqualTo(15));
    });

    test('loads again when the file is damaged', () async {
      file.writeAsStringSync('this is not a database' * 100);
      final client = connect(open(), FakeClock());
      expect(await client.fetch(names(() => ['new'])), ['new']);
      await client.close();
    });
  });
}
