import 'dart:async';
import 'dart:convert';

import 'package:postgres/postgres.dart';

import 'json.dart';
import 'store.dart';

/// The statements that create the tables, for your own migrations.
/// [PostgresStore.createTables] runs the same ones, which change nothing if the
/// tables exist.
const postgresTables = [
  '''
CREATE TABLE IF NOT EXISTS headwater_partitions (
  partition text COLLATE "C" PRIMARY KEY,
  epoch text NOT NULL DEFAULT gen_random_uuid()::text,
  position bigint NOT NULL DEFAULT 0,
  oldest bigint NOT NULL DEFAULT 0,
  floor bigint NOT NULL DEFAULT 0
)''',
  '''
CREATE TABLE IF NOT EXISTS headwater_records (
  partition text COLLATE "C" NOT NULL,
  collection text COLLATE "C" NOT NULL,
  id text COLLATE "C" NOT NULL,
  revision bigint NOT NULL,
  position bigint NOT NULL,
  value json,
  PRIMARY KEY (partition, collection, id)
)''',
  '''
CREATE INDEX IF NOT EXISTS headwater_records_removed
  ON headwater_records (partition, position) WHERE value IS NULL''',
  '''
CREATE TABLE IF NOT EXISTS headwater_changes (
  partition text COLLATE "C" NOT NULL,
  position bigint NOT NULL,
  collection text COLLATE "C" NOT NULL,
  id text COLLATE "C" NOT NULL,
  principal text COLLATE "C",
  write_id text COLLATE "C",
  changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (partition, position, collection, id)
)''',
  '''
CREATE INDEX IF NOT EXISTS headwater_changes_record
  ON headwater_changes (partition, collection, id, position)''',
  '''
CREATE TABLE IF NOT EXISTS headwater_receipts (
  partition text COLLATE "C" NOT NULL,
  principal text COLLATE "C" NOT NULL,
  id text COLLATE "C" NOT NULL,
  digest text NOT NULL,
  receipt json NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (partition, principal, id)
)''',
  '''
CREATE INDEX IF NOT EXISTS headwater_receipts_created
  ON headwater_receipts (created_at)''',
];

const _channel = 'headwater';

TypedValue<Object> _text(String? value) => TypedValue(Type.text, value);
TypedValue<Object> _number(int value) => TypedValue(Type.bigInteger, value);
TypedValue<Object> _texts(Iterable<String> values) =>
    TypedValue(Type.textArray, values.toList());
TypedValue<Object> _time(DateTime value) =>
    TypedValue(Type.timestampTz, value.toUtc());

/// Runs a statement and returns its rows by the names of the columns.
Future<List<Json>> _run(
  Session session,
  String sql, [
  List<TypedValue<Object>> values = const [],
]) async {
  final rows = await session.execute(sql, parameters: values);
  return [for (final row in rows) row.toColumnMap()];
}

StoredRecord _toRecord(Json row) => StoredRecord(
  collection: row['collection']! as String,
  id: row['id']! as String,
  revision: row['revision']! as int,
  value: row['value'] as Json?,
);

/// Saves records, changes and receipts in PostgreSQL 13 or later.
///
/// Writes of one partition run one after the other, on all servers together. So
/// their changes become visible in the order of their positions, and a write
/// that arrives twice at the same time is applied once.
///
/// The tables are the same as those of the server for Node.js, so both can use
/// one database at the same time.
final class PostgresStore implements SyncStore<Session> {
  /// Creates a store.
  ///
  /// [connect] opens a connection that does not belong to the [pool]. The store
  /// keeps it to hear of changes, also those by other servers:
  ///
  /// ```dart
  /// final store = PostgresStore(
  ///   Pool.withEndpoints([endpoint], settings: settings),
  ///   connect: () => Connection.open(endpoint, settings: settings),
  /// );
  /// ```
  PostgresStore(this.pool, {required this.connect});

  /// Where transactions run.
  final Pool<Object?> pool;

  /// Opens a connection to hear of changes.
  final Future<Connection> Function() connect;

  /// Creates the tables that are missing.
  Future<void> createTables() => _transaction('BEGIN', (session) async {
    // Two servers that start together would otherwise get in each other's way.
    await _run(session, "SELECT pg_advisory_xact_lock(hashtext('headwater'))");
    for (final statement in postgresTables) {
      await _run(session, statement);
    }
  });

  @override
  Future<T> read<T>(
    String partition,
    Future<T> Function(StoreReader reader) work,
  ) async {
    Future<(T,)?> attempt() => _transaction(
      'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY',
      (session) async {
        final rows = await _run(
          session,
          'SELECT epoch, position, oldest FROM headwater_partitions '
          r'WHERE partition = $1',
          [_text(partition)],
        );
        if (rows.isEmpty) return null;
        final PartitionState state = (
          epoch: rows.single['epoch']! as String,
          position: rows.single['position']! as int,
          oldest: rows.single['oldest']! as int,
        );
        return (await work(_Reader(session, partition, state)),);
      },
    );
    var result = await attempt();
    if (result == null) {
      await _transaction('BEGIN', (session) => _create(session, partition));
      result = await attempt();
    }
    return result!.$1;
  }

  @override
  Future<T> write<T>(
    String partition,
    Future<T> Function(StoreWriter<Session> writer) work,
  ) => _transaction('BEGIN', (session) async {
    await _run(session, "SET LOCAL lock_timeout = '10s'");
    final (:position, :floor) = await _lock(session, partition);
    return work(_Writer(session, partition, position, floor));
  });

  Future<void> _create(Session session, String partition) => _run(
    session,
    r'INSERT INTO headwater_partitions (partition) VALUES ($1) '
    'ON CONFLICT DO NOTHING',
    [_text(partition)],
  );

  /// Waits until no one else writes to the partition.
  Future<({int position, int floor})> _lock(
    Session session,
    String partition,
  ) async {
    Future<List<Json>> lock() => _run(
      session,
      'SELECT position, floor FROM headwater_partitions '
      r'WHERE partition = $1 FOR UPDATE',
      [_text(partition)],
    );
    var rows = await lock();
    if (rows.isEmpty) {
      await _create(session, partition);
      rows = await lock();
    }
    return (
      position: rows.single['position']! as int,
      floor: rows.single['floor']! as int,
    );
  }

  /// `runTx` does not tell whether a lost connection was lost before or during
  /// the end of the transaction, so this is done here.
  Future<T> _transaction<T>(
    String begin,
    Future<T> Function(Session session) work,
  ) => pool.withConnection((connection) async {
    await connection.execute(begin);
    final T result;
    try {
      result = await work(connection);
      // PostgreSQL would undo everything and call it a success. This happens if
      // an error of the database was caught and ignored.
      if (connection.transactionStatus != TransactionStatus.transaction) {
        throw StateError('A statement failed, or ended the transaction.');
      }
    } on Object {
      try {
        await connection.execute('ROLLBACK');
      } on Object {
        // The pool closes a connection that is not usable.
      }
      rethrow;
    }
    try {
      await connection.execute('COMMIT');
    } on Object catch (error, stack) {
      // After an error like this, PostgreSQL is sure that nothing was saved. If
      // the connection ended instead, nobody knows.
      if (error is ServerException && error.severity == Severity.error) rethrow;
      Error.throwWithStackTrace(UnknownOutcome(error), stack);
    }
    return result;
  });

  @override
  Future<Future<void> Function()> listen(
    void Function(String? partition, Set<String>? collections) onChange,
  ) async {
    final listener = _Listener(connect, onChange);
    await listener.start();
    return listener.stop;
  }

  @override
  Future<void> prune({
    required DateTime changes,
    required DateTime receipts,
  }) async {
    await _transaction(
      'BEGIN',
      (session) => _run(
        session,
        r'DELETE FROM headwater_receipts WHERE created_at < $1',
        [_time(receipts)],
      ),
    );
    for (final partition in await _names()) {
      await _transaction('BEGIN', (session) async {
        await _lock(session, partition);
        final rows = await _run(
          session,
          'SELECT max(position) AS cut FROM headwater_changes '
          r'WHERE partition = $1 AND changed_at < $2',
          [_text(partition), _time(changes)],
        );
        final cut = rows.single['cut'] as int?;
        if (cut == null) return;
        final values = [_text(partition), _number(cut)];
        await _run(
          session,
          r'DELETE FROM headwater_changes WHERE partition = $1 AND position <= $2',
          values,
        );
        await _run(session, r'''
WITH gone AS (
  DELETE FROM headwater_records
  WHERE partition = $1 AND position <= $2 AND value IS NULL RETURNING revision
)
UPDATE headwater_partitions SET oldest = $2,
  floor = greatest(floor, (SELECT coalesce(max(revision), 0) FROM gone))
WHERE partition = $1''', values);
      });
    }
  }

  @override
  Future<void> resetAfterRestore() async {
    for (final partition in await _names()) {
      await _transaction('BEGIN', (session) async {
        await _lock(session, partition);
        final values = [_text(partition), _number(revisionStep)];
        await _run(
          session,
          'UPDATE headwater_partitions SET epoch = gen_random_uuid()::text, '
          r'floor = floor + $2 WHERE partition = $1',
          values,
        );
        await _run(
          session,
          'UPDATE headwater_records '
          r'SET revision = revision + $2 WHERE partition = $1',
          values,
        );
        await _notify(session, partition, null);
      });
    }
  }

  Future<List<String>> _names() => _transaction('BEGIN', (session) async {
    final rows = await _run(
      session,
      'SELECT partition FROM headwater_partitions',
    );
    return [for (final row in rows) row['partition']! as String];
  });
}

Future<void> _notify(
  Session session,
  String partition,
  Set<String>? collections,
) => _run(session, r'SELECT pg_notify($1, $2)', [
  _text(_channel),
  _text(jsonEncode([partition, collections?.toList()])),
]);

final class _Reader implements StoreReader {
  _Reader(this._session, this._partition, this._state);

  final Session _session;
  final String _partition;
  final PartitionState _state;

  @override
  Future<PartitionState> state() async => _state;

  @override
  Future<List<StoredRecord>> existing(
    List<String> collections,
    ({String collection, String id})? after,
    int limit,
  ) async {
    final rows = await _run(
      _session,
      r'''
SELECT collection, id, revision, value FROM headwater_records
WHERE partition = $1 AND collection = ANY($2) AND value IS NOT NULL
  AND ($3::text IS NULL OR (collection, id) > ($3::text, $4::text))
ORDER BY collection, id LIMIT $5''',
      [
        _text(_partition),
        _texts(collections),
        _text(after?.collection),
        _text(after?.id),
        _number(limit),
      ],
    );
    return rows.map(_toRecord).toList();
  }

  @override
  Future<ChangePage> changes(
    List<String> collections,
    int position,
    int limit,
    String principal,
  ) async {
    final log = await _run(
      _session,
      r'''
SELECT position FROM headwater_changes
WHERE partition = $1 AND position > $2 AND collection = ANY($3)
ORDER BY position LIMIT $4''',
      [
        _text(_partition),
        _number(position),
        _texts(collections),
        _number(limit + 1),
      ],
    );
    final positions = [for (final row in log) row['position']! as int];
    var end = _state.position;
    var hasMore = false;
    if (positions.length > limit) {
      final next = positions[limit];
      end = positions.lastWhere((each) => each < next, orElse: () => next);
      hasMore =
          next > end ||
          (await _run(
            _session,
            r'''
SELECT 1 FROM headwater_changes
WHERE partition = $1 AND position > $2 AND collection = ANY($3) LIMIT 1''',
            [_text(_partition), _number(end), _texts(collections)],
          )).isNotEmpty;
    }
    final rows = await _run(
      _session,
      r'''
SELECT r.collection, r.id, r.revision, r.value, ARRAY(
  SELECT DISTINCT c.write_id FROM headwater_changes c
  WHERE c.partition = $1 AND c.collection = r.collection AND c.id = r.id
    AND c.position > $2 AND c.principal = $5
) AS writes
FROM headwater_records r
WHERE r.partition = $1 AND (r.collection, r.id) IN (
  SELECT collection, id FROM headwater_changes
  WHERE partition = $1 AND position > $2 AND position <= $3
    AND collection = ANY($4)
)''',
      [
        _text(_partition),
        _number(position),
        _number(end),
        _texts(collections),
        _text(principal),
      ],
    );
    return (
      records: [
        for (final row in rows)
          ChangedRecord(
            _toRecord(row),
            (row['writes']! as List<Object?>).cast<String>(),
          ),
      ],
      position: end,
      hasMore: hasMore,
    );
  }
}

final class _Writer implements StoreWriter<Session> {
  _Writer(this.db, this._partition, this._position, this._floor);

  @override
  final Session db;

  final String _partition;
  int _position;
  final int _floor;

  @override
  Future<SavedReceipt?> receipt(String principal, String id) async {
    final rows = await _run(
      db,
      'SELECT digest, receipt FROM headwater_receipts '
      r'WHERE partition = $1 AND principal = $2 AND id = $3',
      [_text(_partition), _text(principal), _text(id)],
    );
    if (rows.isEmpty) return null;
    return (
      digest: rows.single['digest']! as String,
      receipt: Receipt.fromJson(rows.single['receipt']! as Json),
    );
  }

  @override
  Future<void> saveReceipt(
    String principal,
    String id,
    SavedReceipt receipt,
  ) => _run(
    db,
    'INSERT INTO headwater_receipts (partition, principal, id, digest, receipt) '
    r'VALUES ($1, $2, $3, $4, $5::text::json)',
    [
      _text(_partition),
      _text(principal),
      _text(id),
      _text(receipt.digest),
      _text(jsonEncode(receipt.receipt.toJson())),
    ],
  );

  @override
  Future<StoredRecord?> record(String collection, String id) async {
    final rows = await _run(
      db,
      'SELECT collection, id, revision, value FROM headwater_records '
      r'WHERE partition = $1 AND collection = $2 AND id = $3',
      [_text(_partition), _text(collection), _text(id)],
    );
    return rows.isEmpty ? null : _toRecord(rows.single);
  }

  @override
  Future<T> attempt<T>(Future<T> Function() work) async {
    await _run(db, 'SAVEPOINT headwater');
    try {
      final result = await work();
      await _run(db, 'RELEASE SAVEPOINT headwater');
      return result;
    } on Object {
      await _run(db, 'ROLLBACK TO SAVEPOINT headwater');
      rethrow;
    }
  }

  @override
  Future<List<StoredRecord>> save(
    List<RecordChange> changes,
    WriteSource? source,
  ) async {
    final collections = _texts(changes.map((change) => change.collection));
    final ids = _texts(changes.map((change) => change.id));
    final known = {
      for (final row in await _run(
        db,
        r'''
SELECT r.collection, r.id, r.revision FROM headwater_records r
JOIN unnest($2::text[], $3::text[]) AS c (collection, id)
  ON r.collection = c.collection AND r.id = c.id
WHERE r.partition = $1''',
        [_text(_partition), collections, ids],
      ))
        (row['collection'], row['id']): row['revision']! as int,
    };
    final records = [
      for (final (:collection, :id, :value) in changes)
        StoredRecord(
          collection: collection,
          id: id,
          revision: (known[(collection, id)] ?? _floor) + 1,
          value: value,
        ),
    ];
    _position++;
    final place = [_text(_partition), _number(_position), collections, ids];
    await _run(
      db,
      r'''
INSERT INTO headwater_records (partition, position, collection, id, revision, value)
SELECT $1, $2, c.collection, c.id, c.revision, nullif(c.value, '')::json
FROM unnest($3::text[], $4::text[], $5::bigint[], $6::text[])
  AS c (collection, id, revision, value)
ON CONFLICT (partition, collection, id) DO UPDATE
  SET position = excluded.position, revision = excluded.revision, value = excluded.value''',
      [
        ...place,
        TypedValue(Type.bigIntegerArray, [
          for (final record in records) record.revision,
        ]),
        // The package cannot send an array with NULL in it.
        _texts([
          for (final record in records)
            record.value == null ? '' : jsonEncode(record.value),
        ]),
      ],
    );
    await _run(
      db,
      r'''
INSERT INTO headwater_changes (partition, position, collection, id, principal, write_id)
SELECT $1, $2, c.collection, c.id, $5, $6
FROM unnest($3::text[], $4::text[]) AS c (collection, id)''',
      [...place, _text(source?.principal), _text(source?.write)],
    );
    await _run(
      db,
      r'UPDATE headwater_partitions SET position = $2 WHERE partition = $1',
      [_text(_partition), _number(_position)],
    );
    final names = {for (final record in records) record.collection};
    // PostgreSQL allows 8,000 bytes. Without the names, everyone looks.
    final size = utf8.encode(jsonEncode([_partition, names.toList()])).length;
    await _notify(db, _partition, size < 7900 ? names : null);
    return records;
  }
}

/// Keeps a connection that hears of changes, and opens it again if it is lost.
final class _Listener {
  _Listener(this._connect, this._onChange);

  final Future<Connection> Function() _connect;
  final void Function(String? partition, Set<String>? collections) _onChange;

  Connection? _connection;
  Timer? _timer;
  bool _isStopped = false;

  Future<void> start() async {
    final connection = await _connect();
    connection.channels.all.listen((notification) {
      if (notification.channel != _channel) return;
      if (jsonDecode(notification.payload) case [
        final String partition,
        final List<Object?>? collections,
      ]) {
        _onChange(partition, collections?.cast<String>().toSet());
      }
    }, onError: (Object _) {});
    try {
      await connection.execute('LISTEN $_channel');
    } on Object {
      connection.close(force: true).ignore();
      rethrow;
    }
    if (_isStopped) return connection.close(force: true);
    _connection = connection;
    unawaited(
      connection.closed.then((_) => _retry(), onError: (_) => _retry()),
    );
  }

  void _retry() {
    _connection = null;
    if (_isStopped) return;
    _timer = Timer(const Duration(seconds: 1), () async {
      try {
        await start();
      } on Object {
        return _retry();
      }
      // What changed in between was not reported.
      if (!_isStopped) _onChange(null, null);
    });
  }

  Future<void> stop() async {
    _isStopped = true;
    _timer?.cancel();
    await _connection?.close(force: true);
  }
}
