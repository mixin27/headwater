@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:headwater_core/headwater_core.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_testing/sync_store_contract.dart';
import 'package:test/test.dart';

final class _NoMigration implements QueryExecutorUser {
  @override
  int get schemaVersion => 1;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}

/// Reports commits that fail.
final class _Commits extends QueryInterceptor {
  _Commits({this.canRollBack = true});

  final bool canRollBack;
  final Completer<Object> firstFailure = Completer();

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    try {
      await super.commitTransaction(inner);
    } on Object catch (error) {
      if (!firstFailure.isCompleted) firstFailure.complete(error);
      rethrow;
    }
  }

  @override
  Future<void> rollbackTransaction(TransactionExecutor inner) async {
    await super.rollbackTransaction(inner);
    if (!canRollBack) throw StateError('The connection is gone');
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  HeadwaterDatabase open(File file) {
    final database = HeadwaterDatabase(
      NativeDatabase(
        file,
        setup: (raw) => raw.execute('PRAGMA busy_timeout = 5000'),
      ),
    );
    addTearDown(database.close);
    return database;
  }

  testSyncStore(() {
    final database = HeadwaterDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    return DriftSyncStore(database);
  });

  late File file;
  setUp(() {
    final directory = Directory.systemTemp.createTempSync('headwater_sync');
    addTearDown(() => directory.deleteSync(recursive: true));
    file = File('${directory.path}/data.sqlite');
  });
  const scope = DataScope();
  StoredEntry entry(String id, int sequence) => StoredEntry(
    id: id,
    sequence: sequence,
    status: OutboxStatus.waiting,
    records: {const RecordRef('c', '1')},
    createdAt: DateTime.utc(2026),
    changedAt: DateTime.utc(2026),
    body: '{}',
  );

  test('two connections do not write at the same time', () async {
    final stores = [
      for (var i = 0; i < 2; i++)
        DriftSyncStore(
          HeadwaterDatabase(NativeDatabase.createInBackground(file)),
        ),
    ];
    for (final store in stores) {
      addTearDown(store.database.close);
      await store.read((reader) => reader.lastSequence(scope));
    }
    await Future.wait([
      for (var i = 0; i < 30; i++)
        stores[i % 2].write((writer) async {
          final last = await writer.lastSequence(scope);
          await writer.putEntry(scope, entry('$i', last + 1));
        }),
    ]);
    expect(await stores.first.read((r) => r.lastSequence(scope)), 30);
  });

  test('waits while another connection holds the database', () async {
    final other = NativeDatabase(file);
    await other.ensureOpen(_NoMigration());
    final store = DriftSyncStore(HeadwaterDatabase(NativeDatabase(file)));
    addTearDown(store.database.close);
    for (final id in ['first use', 'later']) {
      await other.runCustom('BEGIN IMMEDIATE');
      var runs = 0;
      final saved = store.write((writer) {
        runs++;
        return writer.putEntry(scope, entry(id, 1));
      });
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(runs, 0);
      await other.runCustom('COMMIT');
      await saved;
      expect(runs, 1);
      expect(await store.read((r) => r.entry(scope, id)), isNotNull);
    }
    // An error of the action itself is not tried again.
    var runs = 0;
    await expectLater(
      store.write((writer) async {
        runs++;
        throw const FormatException('database is locked');
      }),
      throwsFormatException,
    );
    expect(runs, 1);
    await other.close();
  });

  group('while another connection reads at the commit', () {
    late NativeDatabase other;
    late DriftSyncStore store;
    var runs = 0;

    Future<void> prepare(_Commits commits) async {
      runs = 0;
      store = DriftSyncStore(
        HeadwaterDatabase(NativeDatabase(file).interceptWith(commits)),
      );
      addTearDown(store.database.close);
      expect(await store.read((r) => r.entries(scope)), isEmpty);
      other = NativeDatabase(file);
      addTearDown(other.close);
      await other.ensureOpen(_NoMigration());
      await other.runCustom('BEGIN');
      await other.runSelect('SELECT * FROM headwater_sync_outbox', const []);
    }

    // Each run saves a different entry, so a run that is left over shows.
    Future<String> add() => store.write((writer) async {
      final id = 'run ${++runs}';
      final last = await writer.lastSequence(scope);
      await writer.putEntry(scope, entry(id, last + 1));
      return id;
    });

    Future<List<String>> saved() async => [
      for (final entry in await store.read((r) => r.entries(scope))) entry.id,
    ];

    test('a write waits and is saved once', () async {
      final commits = _Commits();
      await prepare(commits);
      final adding = add();
      // Ends the test at once if the write fails instead of waiting.
      final error = await Future.any([
        commits.firstFailure.future,
        adding.then<Object>((_) => 'saved while the other connection read'),
      ]);
      expect('$error', contains('database is locked'));
      await other.runCustom('COMMIT');
      final id = await adding;
      expect(await saved(), [id]);
      expect(runs, greaterThan(1));
    });

    test('a write that may not be undone is not repeated', () async {
      await prepare(_Commits(canRollBack: false));
      await expectLater(add(), throwsA(isA<CouldNotRollBackException>()));
      expect(runs, 1);
      await other.runCustom('COMMIT');
    });
  });

  test('tables of a newer version are left alone', () async {
    final first = DriftSyncStore(open(file));
    await first.write((writer) => writer.putEntry(scope, entry('a', 1)));
    await first.database.customStatement(
      "UPDATE headwater_meta SET value = 99 WHERE name = 'sync'",
    );
    final second = DriftSyncStore(open(file));
    await expectLater(
      second.read((reader) => reader.entries(scope)),
      throwsA(isA<StorageFailure>()),
    );
    await expectLater(
      second.write((writer) => writer.clear(scope)),
      throwsA(isA<StorageFailure>()),
    );
    final rows = await second.database
        .customSelect('SELECT id FROM headwater_sync_outbox')
        .get();
    expect(rows, hasLength(1));
  });

  test('a full disk saves nothing, and works again with space', () async {
    final store = DriftSyncStore(open(file));
    await store.write((writer) => writer.putEntry(scope, entry('a', 1)));
    final pages = await store.database.customSelect('PRAGMA page_count').get();
    await store.database.customStatement(
      'PRAGMA max_page_count = ${pages.single.data.values.single}',
    );
    Future<void> addLarge() => store.write((writer) async {
      await writer.putEntry(scope, entry('b', 2));
      await writer.putRecord(
        scope,
        StoredRecord(const RecordRef('c', '1'), shown: 'x' * 100000),
      );
    });
    await expectLater(addLarge(), throwsA(anything));
    Future<int> count() async =>
        (await store.read((reader) => reader.entries(scope))).length;
    expect(await count(), 1);
    await store.database.customStatement('PRAGMA max_page_count = 1000000');
    await addLarge();
    expect(await count(), 2);
  });

  test('the cache can be emptied without losing writes', () async {
    final database = open(file);
    final store = DriftSyncStore(database);
    await store.write((writer) => writer.putEntry(scope, entry('a', 1)));
    final cache = DriftCacheStore(database);
    await cache.clear(scope);
    await cache.prune(DateTime.utc(2100));
    expect(await store.read((r) => r.entries(scope)), hasLength(1));
  });

  test('a damaged file fails and is not replaced', () async {
    final damaged = 'this is not a database' * 100;
    file.writeAsStringSync(damaged);
    final store = DriftSyncStore(open(file));
    await expectLater(
      store.read((reader) => reader.entries(scope)),
      throwsA(anything),
    );
    expect(file.readAsStringSync(), damaged);
  });
}
