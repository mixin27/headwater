@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:headwater_server/headwater_server.dart';
import 'package:headwater_server/postgres.dart';
import 'package:postgres/postgres.dart';
import 'package:test/test.dart';

import 'support/postgres.dart';
import 'support/requests.dart';

void main() {
  group('PostgreSQL', skip: databaseUrl == null ? 'No database' : false, () {
    late TestDatabase database;
    setUpAll(() async => database = await TestDatabase.open());
    tearDownAll(() => database.close());

    /// Users of their own, so that the tests do not see each other's records.
    (SyncServer<SyncSession, Session>, List<Object>) openNotes(
      String partition, {
      FutureOr<void> Function(Json input, DeviceWrite<SyncSession, Session>)?
      run,
      PostgresStore? store,
    }) {
      final errors = <Object>[];
      final sync = SyncServer<SyncSession, Session>(
        store: store ?? database.store,
        authenticate: (_) => SyncSession(partition: partition, principal: 'a'),
        feeds: {
          'shop': const ServerFeed(collections: {'notes'}),
        },
        operations: {
          'note': ServerOperation<SyncSession, Session, Json>(
            parse: (input, _) => input,
            run: (input, write) async {
              write.put('notes', write.id, input);
              await run?.call(input, write);
            },
          ),
        },
        onError: (error, _, _) => errors.add(error),
      );
      return (sync, errors);
    }

    Json note(String id, [Json input = const {}]) => write(id, 'note', input);

    test(
      "the app's own tables change with the records, or not at all",
      () async {
        await database.pool.execute('CREATE TABLE audit (text text NOT NULL)');
        final (sync, _) = openNotes(
          'own tables',
          run: (input, write) async {
            await write.db.execute(
              r'INSERT INTO audit VALUES ($1)',
              parameters: [TypedValue(Type.text, input['text'] as String?)],
            );
            if (input['text'] == 'no') write.refuse('no');
            if (input['text'] == 'bug') throw StateError('Bug');
          },
        );
        final results = await push(sync, [
          for (final (i, text) in ['yes', 'no', 'bug', null, 'also'].indexed)
            note('$i', {'text': text}),
        ]);
        expect(results.map((result) => result['status']), [
          'applied',
          'rejected',
          'retry',
          'retry',
          'applied',
        ]);
        final rows = await database.pool.execute('SELECT text FROM audit');
        expect(rows.map((row) => row.first), ['yes', 'also']);
        expect((await pullAll(sync)).map((record) => record['id']), ['0', '4']);
      },
    );

    test('an ignored error of the database does not lose the write', () async {
      var isBroken = true;
      Future<void> fail(Session session) async {
        try {
          await session.execute('SELECT 1 / 0');
        } on ServerException {
          // Ignored on purpose.
        }
      }

      final (sync, _) = openNotes(
        'ignored',
        run: (_, write) => isBroken ? fail(write.db) : null,
      );
      expect((await push(sync, [note('1')])).single['status'], 'retry');
      expect(await pullAll(sync), isEmpty);
      isBroken = false;
      expect((await push(sync, [note('1')])).single['status'], 'applied');
      await expectLater(
        sync.change('ignored', (changes) => fail(changes.db)),
        throwsStateError,
      );
    });

    for (final isSaved in [true, false]) {
      test(
        'a connection lost ${isSaved ? 'after' : 'before'} the commit is not '
        'guessed',
        () async {
          final pool = database.newPool();
          addTearDown(pool.close);
          final store = _LossyPool(pool, database.pool, isSaved: isSaved);
          final (sync, errors) = openNotes(
            'lost $isSaved',
            store: database.newStore(store),
          );
          await pull(sync);
          store.isArmed = true;
          final one = note('1', {'a': 1});
          expect(await push(sync, [one]), [
            {'id': '1', 'status': 'unknown'},
          ]);
          expect(errors.single, isA<UnknownOutcome>());
          final again = (await push(sync, [one])).single;
          expect(again['status'], 'applied');
          expect(
            ((again['records']! as List<Object?>).single! as Json)['revision'],
            '1',
          );
        },
      );
    }

    test('a server of PostgreSQL that ends during the commit is not '
        'guessed', () async {
      // The commit waits for this lock, so that the connection can be ended.
      await database.pool.execute('CREATE TABLE slow (id int)');
      await database.pool.execute(r'''
CREATE FUNCTION wait() RETURNS trigger LANGUAGE plpgsql AS
$$ BEGIN PERFORM pg_advisory_xact_lock(8); RETURN NULL; END $$''');
      await database.pool.execute('''
CREATE CONSTRAINT TRIGGER slow AFTER INSERT ON slow
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION wait()''');
      final holder = await database.connect();
      addTearDown(holder.close);
      await holder.execute('SELECT pg_advisory_lock(8)');
      Object? pid = 0;
      final (sync, _) = openNotes(
        'ended',
        run: (_, write) async {
          await write.db.execute('INSERT INTO slow VALUES (1)');
          final rows = await write.db.execute('SELECT pg_backend_pid()');
          pid = rows.single.first;
        },
      );
      final pushed = push(sync, [note('1')]);
      while ((await holder.execute(
        "SELECT 1 FROM pg_locks WHERE pid = $pid AND locktype = 'advisory' "
        'AND NOT granted',
      )).isEmpty) {}
      await holder.execute('SELECT pg_terminate_backend($pid)');
      expect(await pushed, [
        {'id': '1', 'status': 'unknown'},
      ]);
    });

    test('an error at the commit means that nothing was saved', () async {
      await database.pool.execute(
        'CREATE TABLE late (id int UNIQUE DEFERRABLE INITIALLY DEFERRED)',
      );
      await database.pool.execute('INSERT INTO late VALUES (1)');
      final (sync, _) = openNotes(
        'late',
        run: (_, write) => write.db.execute('INSERT INTO late VALUES (1)'),
      );
      expect((await push(sync, [note('1')])).single['status'], 'retry');
      expect(await pullAll(sync), isEmpty);
    });

    test(
      'a hint reaches another server, also after a lost connection',
      () async {
        final name = database.name;
        final (one, _) = openNotes(
          'hints',
          store: database.newStore(database.pool, name),
        );
        final (two, _) = openNotes('hints');
        addTearDown(one.close);
        final response = await one.handle(requestOf('subscribe?feed=shop'));
        final events = StreamIterator(response!.read().transform(utf8.decoder));
        Future<String> next() async {
          expect(await events.moveNext(), isTrue);
          return events.current;
        }

        expect(await next(), contains('ready'));
        await push(two, [note('1')]);
        expect(await next(), contains('changed'));
        final ended = await database.pool.execute(
          r'SELECT pg_terminate_backend(pid) FROM pg_stat_activity '
          r'WHERE application_name = $1',
          parameters: [TypedValue(Type.text, name)],
        );
        expect(ended, hasLength(1));
        // Something may have changed before it listens again, so a hint comes.
        expect(await next(), contains('changed'));
        await push(two, [note('2')]);
        expect(await next(), contains('changed'));
        await events.cancel();
      },
    );

    test('a page is complete, even if old changes are dropped while it is '
        'read', () async {
      final (sync, _) = openNotes('pruned');
      await push(sync, [note('1'), note('2')]);
      final page = await database.store.read('pruned', (reader) async {
        expect((await reader.state()).oldest, 0);
        await database.pool.execute(
          "DELETE FROM headwater_changes WHERE partition = 'pruned'",
        );
        return reader.changes(['notes'], 0, 10, 'a');
      });
      expect(page.records, hasLength(2));
    });

    test('old receipts, changes and removed records are dropped', () async {
      final (sync, _) = openNotes('old');
      await push(sync, [note('1'), note('2')]);
      await sync.change('old', (changes) => changes.remove('notes', '1'));
      final (_, page) = await pull(sync);
      final later = DateTime.now().add(const Duration(minutes: 1));
      await database.store.prune(changes: later, receipts: later);
      expect((await pull(sync, page['cursor'])).$1, 200);
      Future<Object?> count(String table) async => (await database.pool.execute(
        "SELECT count(*) FROM headwater_$table WHERE partition = 'old'",
      )).single.first;
      expect(await count('receipts'), 0);
      expect(await count('changes'), 0);
      expect(await count('records'), 1);
      // The new record must not have a lower revision than the removed one.
      await push(sync, [note('1')]);
      final records = await pullAll(sync);
      expect(records.first['revision'], '3');
    });

    test('after a restored backup, everyone reads again', () async {
      final (sync, _) = openNotes('restored');
      await push(sync, [note('1')]);
      final (_, page) = await pull(sync);
      await database.store.resetAfterRestore();
      expect((await pull(sync, page['cursor'])).$1, 410);
      expect((await pullAll(sync)).single['revision'], '1000001');
    });

    test('long names and any text can be saved', () async {
      final (sync, _) = openNotes('ü' * 200);
      const text = 'a\'"\\{},NULL\u2028\u{1F600}';
      await push(sync, [
        note(text, {'null': null, 'text': text, 'number': 1.5}),
      ]);
      expect((await pullAll(sync)).single, {
        'collection': 'notes',
        'id': text,
        'revision': '1',
        'value': {'null': null, 'text': text, 'number': 1.5},
      });
    });

    test('tables can be created by several servers at once', () async {
      await Future.wait([
        for (var i = 0; i < 5; i++) database.store.createTables(),
      ]);
    });
  });
}

/// A pool whose connection ends just before or after a commit.
final class _LossyPool implements Pool<Object?> {
  _LossyPool(this._pool, this._other, {required this.isSaved});

  final Pool<Object?> _pool;
  final Pool<Object?> _other;
  final bool isSaved;
  bool isArmed = false;

  @override
  Future<R> withConnection<R>(
    Future<R> Function(Connection connection) fn, {
    ConnectionSettings? settings,
    Object? locality,
  }) => _pool.withConnection(
    (connection) => fn(_LossyConnection(connection, this)),
  );

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _LossyConnection implements Connection {
  _LossyConnection(this._connection, this._pool);

  final Connection _connection;
  final _LossyPool _pool;

  @override
  TransactionStatus get transactionStatus => _connection.transactionStatus;

  @override
  Future<Result> execute(
    Object query, {
    Object? parameters,
    bool ignoreRows = false,
    QueryMode? queryMode,
    Duration? timeout,
  }) async {
    if (query == 'COMMIT' && _pool.isArmed) {
      _pool.isArmed = false;
      if (_pool.isSaved) await _connection.execute('COMMIT');
      final id = (await _connection.execute(
        'SELECT pg_backend_pid()',
      )).single.first;
      await _pool._other.execute('SELECT pg_terminate_backend($id)');
      await _connection.closed;
    }
    return _connection.execute(query, parameters: parameters);
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
