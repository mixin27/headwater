import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:headwater_core/headwater_core.dart';

import 'outer_zone.dart';

/// Keeps synchronized records and unsent writes in a Drift database.
///
/// Use it with the `SyncEngine` of headwater_sync. It creates its own tables,
/// whose names start with `headwater_sync_`, when first used. They do not affect
/// your app's schema version.
///
/// Unsent writes exist only here, so never delete the database file to free
/// space. The store does not close the database.
final class DriftSyncStore implements DurableSyncStore {
  /// Creates a store in [database].
  DriftSyncStore(this.database);

  /// Where the data is kept.
  final GeneratedDatabase database;

  static const int _version = 1;

  final OuterZone _outer = OuterZone();
  Future<void>? _opening;

  /// Runs [action] in a transaction, after [lock] got the lock it needs.
  Future<R> _run<R>(
    Future<void> Function() lock,
    Future<R> Function() action,
  ) => _outer.run(() async {
    final opening = _opening ??= _whenFree((_) => _open());
    try {
      await opening;
    } on Object {
      // Try again next time. The disk may have been full or locked.
      if (identical(_opening, opening)) _opening = null;
      rethrow;
    }
    return _whenFree(
      (setFinal) => database.transaction(() async {
        // Older versions of Drift start a transaction without any lock.
        await lock();
        setFinal(true);
        final result = await action();
        // Only the commit is left. SQLite refuses it while another connection
        // reads. Drift then rolls back, so nothing of this run is kept.
        setFinal(false);
        return result;
      }),
    );
  });

  /// Runs [action] again while another connection, such as one of a background
  /// task, holds the database. [action] can say that its errors are final. So
  /// is a transaction that could not be rolled back, because its changes may
  /// still be there.
  Future<R> _whenFree<R>(
    Future<R> Function(void Function(bool isFinal) setFinal) action,
  ) async {
    final waiting = Stopwatch()..start();
    var delay = const Duration(milliseconds: 5);
    while (true) {
      var isFinal = false;
      try {
        return await action((value) => isFinal = value);
      } on Object catch (error) {
        if (isFinal ||
            error is CouldNotRollBackException ||
            waiting.elapsed > _longestWait ||
            !'$error'.contains('database is locked')) {
          rethrow;
        }
      }
      await Future<void>.delayed(delay);
      if (delay < const Duration(milliseconds: 100)) delay *= 2;
    }
  }

  static const Duration _longestWait = Duration(seconds: 5);

  @override
  Future<R> read<R>(Future<R> Function(SyncReader reader) action) => _run(
    () => database.customSelect('SELECT 1 FROM headwater_meta').get(),
    () => action(_Rows(database)),
  );

  @override
  Future<R> write<R>(Future<R> Function(SyncWriter writer) action) => _run(
    // Takes SQLite's write lock before anything is read, so that another
    // connection cannot change it in between.
    () => database.customStatement(
      "UPDATE headwater_meta SET value = value WHERE name = 'sync'",
    ),
    () => action(_Rows(database)),
  );

  Future<void> _open() => database.transaction(() async {
    Future<void> execute(String sql) => database.customStatement(sql);
    await execute(
      'CREATE TABLE IF NOT EXISTS headwater_meta '
      '(name TEXT NOT NULL PRIMARY KEY, value INTEGER NOT NULL)',
    );
    final rows = await database
        .customSelect("SELECT value FROM headwater_meta WHERE name = 'sync'")
        .get();
    final found = rows.isEmpty ? null : rows.single.read<int>('value');
    if (found == _version) return;
    // Unsent writes must never be thrown away, so leave unknown tables alone.
    if (found != null) {
      throw StorageFailure(
        cause: UnsupportedError(
          'The sync tables have version $found, and this version of '
          'headwater_drift reads version $_version.',
        ),
      );
    }
    await execute('''
CREATE TABLE headwater_sync_records (
  scope TEXT NOT NULL,
  collection TEXT NOT NULL,
  id TEXT NOT NULL,
  accepted TEXT,
  revision INTEGER,
  shown TEXT,
  pending INTEGER NOT NULL,
  PRIMARY KEY (scope, collection, id)
)''');
    await execute('''
CREATE TABLE headwater_sync_outbox (
  scope TEXT NOT NULL,
  id TEXT NOT NULL,
  sequence INTEGER NOT NULL,
  status TEXT NOT NULL,
  shows INTEGER NOT NULL,
  in_order INTEGER NOT NULL,
  next_try_at INTEGER,
  lease TEXT,
  lease_until INTEGER,
  created_at INTEGER NOT NULL,
  changed_at INTEGER NOT NULL,
  body TEXT NOT NULL,
  PRIMARY KEY (scope, id)
)''');
    await execute(
      'CREATE INDEX headwater_sync_outbox_status '
      'ON headwater_sync_outbox (scope, status, sequence)',
    );
    await execute(
      'CREATE INDEX headwater_sync_outbox_order '
      'ON headwater_sync_outbox (scope, sequence)',
    );
    await execute('''
CREATE TABLE headwater_sync_targets (
  scope TEXT NOT NULL,
  entry TEXT NOT NULL,
  collection TEXT NOT NULL,
  record TEXT NOT NULL,
  status TEXT NOT NULL,
  sequence INTEGER NOT NULL,
  PRIMARY KEY (scope, entry, collection, record)
) WITHOUT ROWID''');
    // Finds what blocks a write without looking at all writes to a record.
    await execute(
      'CREATE INDEX headwater_sync_targets_order ON headwater_sync_targets '
      '(scope, collection, record, status, sequence)',
    );
    await execute('''
CREATE TABLE headwater_sync_links (
  scope TEXT NOT NULL,
  after TEXT NOT NULL,
  entry TEXT NOT NULL,
  PRIMARY KEY (scope, after, entry)
) WITHOUT ROWID''');
    await execute(
      'CREATE INDEX headwater_sync_links_entry '
      'ON headwater_sync_links (scope, entry)',
    );
    await execute('''
CREATE TRIGGER headwater_sync_outbox_deleted
AFTER DELETE ON headwater_sync_outbox
BEGIN
  DELETE FROM headwater_sync_targets
  WHERE scope = OLD.scope AND entry = OLD.id;
  DELETE FROM headwater_sync_links WHERE scope = OLD.scope AND entry = OLD.id;
END''');
    await execute('''
CREATE TABLE headwater_sync_checkpoints (
  scope TEXT NOT NULL,
  feed TEXT NOT NULL,
  version INTEGER NOT NULL,
  cursor TEXT,
  rebuilding INTEGER NOT NULL,
  pulled_at INTEGER,
  PRIMARY KEY (scope, feed)
)''');
    await execute('''
CREATE TABLE headwater_sync_staged (
  scope TEXT NOT NULL,
  feed TEXT NOT NULL,
  collection TEXT NOT NULL,
  id TEXT NOT NULL,
  accepted TEXT,
  revision INTEGER,
  PRIMARY KEY (scope, feed, collection, id)
)''');
    await execute('''
CREATE TABLE headwater_sync_ids (
  scope TEXT NOT NULL,
  collection TEXT NOT NULL,
  id TEXT NOT NULL,
  assigned TEXT NOT NULL,
  PRIMARY KEY (scope, collection, id)
)''');
    await database.customStatement(
      "INSERT INTO headwater_meta VALUES ('sync', ?)",
      [_version],
    );
  });
}

/// The tables, inside a transaction.
final class _Rows implements SyncWriter {
  _Rows(this._database);

  final GeneratedDatabase _database;

  Future<void> _execute(String sql, List<Object?> arguments) =>
      _database.customStatement(sql, arguments);

  Future<List<QueryRow>> _select(String sql, List<Object?> arguments) =>
      _database
          .customSelect(
            sql,
            variables: [
              for (final value in arguments)
                value is int
                    ? Variable.withInt(value)
                    : Variable.withString(value! as String),
            ],
          )
          .get();

  static int _micros(DateTime time) => time.microsecondsSinceEpoch;

  static DateTime _time(int micros) =>
      DateTime.fromMicrosecondsSinceEpoch(micros, isUtc: true);

  static DateTime? _optionalTime(int? micros) =>
      micros == null ? null : _time(micros);

  static StoredRecord _record(QueryRow row) => StoredRecord(
    RecordRef(row.read('collection'), row.read('id')),
    accepted: row.readNullable('accepted'),
    revision: row.readNullable('revision'),
    shown: row.readNullable('shown'),
    isPending: row.read<int>('pending') != 0,
  );

  @override
  Future<StoredRecord?> record(DataScope scope, RecordRef ref) async {
    final rows = await _select(
      'SELECT * FROM headwater_sync_records '
      'WHERE scope = ? AND collection = ? AND id = ?',
      [scope.canonical, ref.collection, ref.id],
    );
    return rows.isEmpty ? null : _record(rows.single);
  }

  @override
  Future<List<StoredRecord>> records(DataScope scope, String collection) async {
    final rows = await _select(
      'SELECT * FROM headwater_sync_records '
      'WHERE scope = ? AND collection = ? ORDER BY id',
      [scope.canonical, collection],
    );
    return rows.map(_record).toList();
  }

  static const String _columns =
      'o.*, '
      '(SELECT json_group_array(json_array(t.collection, t.record)) '
      'FROM headwater_sync_targets t '
      'WHERE t.scope = o.scope AND t.entry = o.id) AS records, '
      '(SELECT json_group_array(l.after) FROM headwater_sync_links l '
      'WHERE l.scope = o.scope AND l.entry = o.id) AS links';

  static StoredEntry _entry(QueryRow row) => StoredEntry(
    id: row.read('id'),
    sequence: row.read('sequence'),
    status: OutboxStatus.values.byName(row.read('status')),
    records: {
      for (final record in _list(row.read('records')))
        if (record case [final String collection, final String id])
          RecordRef(collection, id),
    },
    createdAt: _time(row.read('created_at')),
    changedAt: _time(row.read('changed_at')),
    body: row.read('body'),
    shows: row.read<int>('shows') != 0,
    inOrder: row.read<int>('in_order') != 0,
    after: _list(row.read('links')).cast<String>().toSet(),
    nextTryAt: _optionalTime(row.readNullable('next_try_at')),
    lease: row.readNullable('lease'),
    leaseUntil: _optionalTime(row.readNullable('lease_until')),
  );

  static List<Object?> _list(String json) => jsonDecode(json) as List<Object?>;

  Future<List<StoredEntry>> _entries(
    String where,
    List<Object?> arguments,
  ) async {
    final rows = await _select(
      'SELECT $_columns FROM headwater_sync_outbox o WHERE $where',
      arguments,
    );
    return rows.map(_entry).toList();
  }

  @override
  Future<StoredEntry?> entry(DataScope scope, String id) async =>
      (await _entries('o.scope = ? AND o.id = ?', [
        scope.canonical,
        id,
      ])).firstOrNull;

  @override
  Future<List<StoredEntry>> entries(
    DataScope scope, {
    Set<OutboxStatus>? statuses,
    bool? shows,
  }) {
    final marks = List.filled(statuses?.length ?? 0, '?').join(', ');
    return _entries(
      'o.scope = ?'
      '${statuses == null ? '' : ' AND o.status IN ($marks)'}'
      '${shows == null ? '' : ' AND o.shows = ?'}'
      ' ORDER BY o.sequence',
      [
        scope.canonical,
        ...?statuses?.map((status) => status.name),
        if (shows != null) shows ? 1 : 0,
      ],
    );
  }

  @override
  Future<List<StoredEntry>> entriesOn(DataScope scope, RecordRef ref) =>
      _entries(
        'o.scope = ? AND o.shows = 1 AND o.id IN '
        '(SELECT entry FROM headwater_sync_targets '
        'WHERE scope = ? AND collection = ? AND record = ?) '
        // The plus keeps SQLite from reading all entries in this order.
        'ORDER BY +o.sequence',
        [scope.canonical, scope.canonical, ref.collection, ref.id],
      );

  @override
  Future<List<StoredEntry>> entriesAfter(DataScope scope, String id) =>
      _entries(
        'o.scope = ? AND o.id IN (SELECT entry FROM headwater_sync_links '
        'WHERE scope = ? AND after = ?) ORDER BY +o.sequence',
        [scope.canonical, scope.canonical, id],
      );

  @override
  Future<List<StoredEntry>> ready(
    DataScope scope, {
    required DateTime now,
    required DateTime latest,
    required int limit,
  }) => _entries(
    '''
o.scope = ? AND o.status = 'waiting'
AND (o.next_try_at IS NULL OR o.next_try_at <= ? OR o.next_try_at > ?)
AND NOT EXISTS (
  SELECT 1 FROM headwater_sync_links l
  JOIN headwater_sync_outbox b ON b.scope = l.scope AND b.id = l.after
  WHERE l.scope = o.scope AND l.entry = o.id AND b.status <> 'confirmed'
)
AND NOT EXISTS (
  SELECT 1 FROM headwater_sync_targets own
  WHERE own.scope = o.scope AND own.entry = o.id AND (
    EXISTS (
      SELECT 1 FROM headwater_sync_targets b
      WHERE b.scope = own.scope AND b.collection = own.collection
      AND b.record = own.record AND b.status = 'sending'
    )
    OR (
      o.in_order = 1 OR NOT EXISTS (
        SELECT 1 FROM headwater_sync_records r
        WHERE r.scope = own.scope AND r.collection = own.collection
        AND r.id = own.record AND r.accepted IS NOT NULL
      )
    )
    AND EXISTS (
      SELECT 1 FROM headwater_sync_targets b
      WHERE b.scope = own.scope AND b.collection = own.collection
      AND b.record = own.record
      AND b.status IN ('waiting', 'conflict', 'uncertain')
      AND b.sequence < o.sequence
    )
  )
)
ORDER BY o.sequence LIMIT ?''',
    [scope.canonical, _micros(now), _micros(latest), limit],
  );

  @override
  Future<DateTime?> nextTime(DataScope scope, DateTime now) async {
    final rows = await _select(
      'SELECT MIN(time) AS time FROM ('
      'SELECT next_try_at AS time FROM headwater_sync_outbox '
      "WHERE scope = ? AND status = 'waiting' AND next_try_at > ? "
      'UNION ALL SELECT lease_until FROM headwater_sync_outbox '
      "WHERE scope = ? AND status = 'sending' AND lease_until > ?)",
      [scope.canonical, _micros(now), scope.canonical, _micros(now)],
    );
    return _optionalTime(rows.single.readNullable<int>('time'));
  }

  @override
  Future<Map<OutboxStatus, int>> counts(DataScope scope) async {
    final rows = await _select(
      'SELECT status, COUNT(*) AS n FROM headwater_sync_outbox '
      'WHERE scope = ? GROUP BY status',
      [scope.canonical],
    );
    return {
      for (final row in rows)
        OutboxStatus.values.byName(row.read('status')): row.read('n'),
    };
  }

  @override
  Future<int> lastSequence(DataScope scope) async {
    final rows = await _select(
      'SELECT MAX(sequence) AS last FROM headwater_sync_outbox WHERE scope = ?',
      [scope.canonical],
    );
    return rows.single.readNullable<int>('last') ?? 0;
  }

  @override
  Future<StoredCheckpoint?> checkpoint(DataScope scope, String feed) async {
    final rows = await _select(
      'SELECT * FROM headwater_sync_checkpoints WHERE scope = ? AND feed = ?',
      [scope.canonical, feed],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return StoredCheckpoint(
      version: row.read('version'),
      cursor: row.readNullable('cursor'),
      isRebuilding: row.read<int>('rebuilding') != 0,
      pulledAt: _optionalTime(row.readNullable('pulled_at')),
    );
  }

  @override
  Future<List<StoredRecord>> staged(DataScope scope, String feed) async {
    final rows = await _select(
      'SELECT collection, id, accepted, revision, NULL AS shown, 0 AS pending '
      'FROM headwater_sync_staged WHERE scope = ? AND feed = ? ORDER BY id',
      [scope.canonical, feed],
    );
    return rows.map(_record).toList();
  }

  @override
  Future<String?> assignedId(DataScope scope, RecordRef ref) async {
    final rows = await _select(
      'SELECT assigned FROM headwater_sync_ids '
      'WHERE scope = ? AND collection = ? AND id = ?',
      [scope.canonical, ref.collection, ref.id],
    );
    return rows.firstOrNull?.read<String>('assigned');
  }

  @override
  Future<void> putRecord(DataScope scope, StoredRecord record) => _execute(
    'INSERT OR REPLACE INTO headwater_sync_records VALUES (?, ?, ?, ?, ?, ?, ?)',
    [
      scope.canonical,
      record.ref.collection,
      record.ref.id,
      record.accepted,
      record.revision,
      record.shown,
      record.isPending ? 1 : 0,
    ],
  );

  @override
  Future<void> removeRecord(DataScope scope, RecordRef ref) => _execute(
    'DELETE FROM headwater_sync_records '
    'WHERE scope = ? AND collection = ? AND id = ?',
    [scope.canonical, ref.collection, ref.id],
  );

  @override
  Future<void> putEntry(DataScope scope, StoredEntry entry) async {
    final id = [scope.canonical, entry.id];
    // Also removes the old targets and links.
    await _execute(
      'DELETE FROM headwater_sync_outbox WHERE scope = ? AND id = ?',
      id,
    );
    final nextTryAt = entry.nextTryAt;
    final leaseUntil = entry.leaseUntil;
    await _execute(
      'INSERT INTO headwater_sync_outbox '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        ...id,
        entry.sequence,
        entry.status.name,
        entry.shows ? 1 : 0,
        entry.inOrder ? 1 : 0,
        if (nextTryAt == null) null else _micros(nextTryAt),
        entry.lease,
        if (leaseUntil == null) null else _micros(leaseUntil),
        _micros(entry.createdAt),
        _micros(entry.changedAt),
        entry.body,
      ],
    );
    for (final ref in entry.records) {
      await _execute(
        'INSERT INTO headwater_sync_targets VALUES (?, ?, ?, ?, ?, ?)',
        [
          id.first,
          entry.id,
          ref.collection,
          ref.id,
          entry.status.name,
          entry.sequence,
        ],
      );
    }
    for (final after in entry.after) {
      await _execute('INSERT INTO headwater_sync_links VALUES (?, ?, ?)', [
        id.first,
        after,
        entry.id,
      ]);
    }
  }

  @override
  Future<void> removeFinished(DataScope scope, DateTime before) => _execute(
    'DELETE FROM headwater_sync_outbox WHERE scope = ? AND shows = 0 '
    "AND status IN ('confirmed', 'discarded', 'replaced') AND changed_at < ?",
    [scope.canonical, _micros(before)],
  );

  @override
  Future<void> putCheckpoint(
    DataScope scope,
    String feed,
    StoredCheckpoint? checkpoint,
  ) {
    if (checkpoint == null) {
      return _execute(
        'DELETE FROM headwater_sync_checkpoints WHERE scope = ? AND feed = ?',
        [scope.canonical, feed],
      );
    }
    final pulledAt = checkpoint.pulledAt;
    return _execute(
      'INSERT OR REPLACE INTO headwater_sync_checkpoints '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        scope.canonical,
        feed,
        checkpoint.version,
        checkpoint.cursor,
        checkpoint.isRebuilding ? 1 : 0,
        if (pulledAt == null) null else _micros(pulledAt),
      ],
    );
  }

  @override
  Future<void> stage(DataScope scope, String feed, StoredRecord record) =>
      _execute(
        'INSERT INTO headwater_sync_staged VALUES (?, ?, ?, ?, ?, ?) '
        'ON CONFLICT DO UPDATE '
        'SET accepted = excluded.accepted, revision = excluded.revision '
        'WHERE excluded.revision IS NULL OR revision IS NULL '
        'OR excluded.revision >= revision',
        [
          scope.canonical,
          feed,
          record.ref.collection,
          record.ref.id,
          record.accepted,
          record.revision,
        ],
      );

  @override
  Future<void> clearStaged(DataScope scope, String feed) => _execute(
    'DELETE FROM headwater_sync_staged WHERE scope = ? AND feed = ?',
    [scope.canonical, feed],
  );

  @override
  Future<void> putAssignedId(DataScope scope, RecordRef ref, String id) =>
      _execute(
        'INSERT OR REPLACE INTO headwater_sync_ids VALUES (?, ?, ?, ?)',
        [scope.canonical, ref.collection, ref.id, id],
      );

  @override
  Future<void> clear(DataScope scope) async {
    for (final table in const [
      'records',
      'outbox',
      'checkpoints',
      'staged',
      'ids',
    ]) {
      await _execute('DELETE FROM headwater_sync_$table WHERE scope = ?', [
        scope.canonical,
      ]);
    }
  }
}
