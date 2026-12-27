import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:headwater_core/headwater_core.dart';

import 'outer_zone.dart';
import 'when_free.dart';

/// A database that holds only headwater's tables.
///
/// Use it if your app has no Drift database, or if you want a separate file.
///
/// With only a [DriftCacheStore] in it, you can delete that file at any time
/// while the app is not running. With a `DriftSyncStore`, never delete it: it
/// holds writes that were not sent yet.
final class HeadwaterDatabase extends GeneratedDatabase {
  /// Opens the database.
  HeadwaterDatabase(super.executor);

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  @override
  int get schemaVersion => 1;
}

/// Keeps copies of loaded values in a Drift database.
///
/// It creates its own tables when first used. Their names start with
/// `headwater_`, and they do not affect your app's schema version, so you do not
/// need to change your migrations.
///
/// Use one store for each database. The store does not close the database.
final class DriftCacheStore implements CacheStore {
  /// Creates a store in [database], which can be your app's database or a
  /// [HeadwaterDatabase].
  ///
  /// At most [maxEntries] values are kept. The ones confirmed longest ago are
  /// removed first.
  DriftCacheStore(this.database, {this.maxEntries = 1000}) {
    if (maxEntries < 1) {
      throw const ConfigurationFailure('maxEntries must be at least 1.');
    }
  }

  /// Where the values are kept.
  final GeneratedDatabase database;

  /// How many values are kept, for all scopes together.
  final int maxEntries;

  static const int _version = 1;

  final OuterZone _outer = OuterZone();
  Future<void>? _opening;

  Future<R> _run<R>(Future<R> Function() action) => _outer.run(() async {
    final opening = _opening ??= whenFree((_) => _open());
    try {
      await opening;
    } on Object {
      // Try again next time. The disk may have been full or locked.
      if (identical(_opening, opening)) _opening = null;
      rethrow;
    }
    // Each action is one statement or transaction, and has the same result if it
    // runs again.
    return whenFree((_) => action());
  });

  Future<void> _open() => database.transaction(() async {
    await _execute(
      'CREATE TABLE IF NOT EXISTS headwater_meta '
      '(name TEXT NOT NULL PRIMARY KEY, value INTEGER NOT NULL)',
    );
    final rows = await database
        .customSelect("SELECT value FROM headwater_meta WHERE name = 'cache'")
        .get();
    final found = rows.isEmpty ? null : rows.single.read<int>('value');
    if (found == _version) return;
    // Another version of this package wrote these tables. They hold only
    // copies, so start again.
    await _execute('DROP TABLE IF EXISTS headwater_cache_tags');
    await _execute('DROP TABLE IF EXISTS headwater_cache');
    await _execute('''
CREATE TABLE headwater_cache (
  scope TEXT NOT NULL,
  key TEXT NOT NULL,
  data TEXT NOT NULL,
  schema TEXT NOT NULL,
  version INTEGER NOT NULL,
  validated_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  etag TEXT,
  last_modified TEXT,
  fresh_for INTEGER,
  must_revalidate INTEGER NOT NULL,
  invalidated INTEGER NOT NULL,
  PRIMARY KEY (scope, key)
)''');
    await _execute(
      'CREATE INDEX headwater_cache_expiry ON headwater_cache (expires_at)',
    );
    await _execute(
      'CREATE INDEX headwater_cache_age ON headwater_cache (validated_at)',
    );
    await _execute('''
CREATE TABLE headwater_cache_tags (
  scope TEXT NOT NULL,
  tag TEXT NOT NULL,
  key TEXT NOT NULL,
  PRIMARY KEY (scope, tag, key)
) WITHOUT ROWID''');
    await _execute(
      'CREATE INDEX headwater_cache_tags_key '
      'ON headwater_cache_tags (scope, key)',
    );
    await _execute('''
CREATE TRIGGER headwater_cache_deleted AFTER DELETE ON headwater_cache
BEGIN
  DELETE FROM headwater_cache_tags WHERE scope = OLD.scope AND key = OLD.key;
END''');
    await _execute(
      "INSERT OR REPLACE INTO headwater_meta VALUES ('cache', ?)",
      [_version],
    );
  });

  Future<void> _execute(String sql, [List<Object?> arguments = const []]) =>
      database.customStatement(sql, arguments);

  @override
  Future<StoredValue?> read(DataScope scope, QueryKey key) => _run(() async {
    final variables = [
      Variable.withString(scope.canonical),
      Variable.withString(key.canonical),
    ];
    final row = await database
        .customSelect(
          'SELECT *, (SELECT json_group_array(tag) FROM headwater_cache_tags t '
          'WHERE t.scope = c.scope AND t.key = c.key) AS tags '
          'FROM headwater_cache c WHERE scope = ? AND key = ?',
          variables: variables,
        )
        .getSingleOrNull();
    if (row == null) return null;
    final freshFor = row.readNullable<int>('fresh_for');
    final validators = Validators(
      etag: row.readNullable<String>('etag'),
      lastModified: row.readNullable<String>('last_modified'),
    );
    return StoredValue(
      data: row.read<String>('data'),
      schema: row.read<String>('schema'),
      version: row.read<int>('version'),
      validatedAt: _time(row.read<int>('validated_at')),
      expiresAt: _time(row.read<int>('expires_at')),
      info: ResponseInfo(
        validators: validators.isEmpty ? null : validators,
        freshFor: freshFor == null ? null : Duration(microseconds: freshFor),
        mustRevalidate: row.read<int>('must_revalidate') != 0,
      ),
      tags: _tags(row.read<String>('tags')),
      invalidated: row.read<int>('invalidated') != 0,
    );
  });

  static DateTime _time(int microseconds) =>
      DateTime.fromMicrosecondsSinceEpoch(microseconds, isUtc: true);

  static Set<String> _tags(String json) =>
      (jsonDecode(json) as List<Object?>).cast<String>().toSet();

  @override
  Future<void> write(DataScope scope, QueryKey key, StoredValue value) => _run(
    () => database.transaction(() async {
      final id = [scope.canonical, key.canonical];
      // Also removes the old tags.
      await _execute(
        'DELETE FROM headwater_cache WHERE scope = ? AND key = ?',
        id,
      );
      final info = value.info;
      await _execute(
        'INSERT INTO headwater_cache VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          ...id,
          value.data,
          value.schema,
          value.version,
          value.validatedAt.microsecondsSinceEpoch,
          value.expiresAt.microsecondsSinceEpoch,
          info.validators?.etag,
          info.validators?.lastModified,
          info.freshFor?.inMicroseconds,
          info.mustRevalidate ? 1 : 0,
          value.invalidated ? 1 : 0,
        ],
      );
      for (final tag in value.tags) {
        await _execute('INSERT INTO headwater_cache_tags VALUES (?, ?, ?)', [
          id.first,
          tag,
          id.last,
        ]);
      }
    }),
  );

  @override
  Future<void> invalidate(DataScope scope, StoreSelection selection) =>
      _run(() {
        final (where, arguments) = _where(scope, selection);
        return _execute(
          'UPDATE headwater_cache SET invalidated = 1 WHERE $where',
          arguments,
        );
      });

  @override
  Future<void> remove(DataScope scope, StoreSelection selection) => _run(() {
    final (where, arguments) = _where(scope, selection);
    return _execute('DELETE FROM headwater_cache WHERE $where', arguments);
  });

  static (String, List<Object?>) _where(
    DataScope scope,
    StoreSelection selection,
  ) {
    final id = scope.canonical;
    switch (selection) {
      case KeySelection(:final key, exact: true):
        return ('scope = ? AND key = ?', [id, key.canonical]);
      case KeySelection(:final key):
        // Longer keys continue with a comma, which comes right before a minus
        // sign. The range can use the primary key.
        final start = key.canonical.substring(0, key.canonical.length - 1);
        return (
          'scope = ? AND (key = ? OR key >= ? AND key < ?)',
          [id, key.canonical, '$start,', '$start-'],
        );
      case TagSelection(:final tags):
        final marks = List.filled(tags.length, '?').join(', ');
        return (
          'scope = ? AND key IN (SELECT key FROM headwater_cache_tags '
              'WHERE scope = ? AND tag IN ($marks))',
          [id, id, ...tags],
        );
    }
  }

  @override
  Future<void> clear(DataScope scope) => _run(
    () => _execute('DELETE FROM headwater_cache WHERE scope = ?', [
      scope.canonical,
    ]),
  );

  @override
  Future<void> prune(DateTime now) => _run(
    () => database.transaction(() async {
      await _execute('DELETE FROM headwater_cache WHERE expires_at <= ?', [
        now.microsecondsSinceEpoch,
      ]);
      await _execute(
        'DELETE FROM headwater_cache WHERE rowid IN (SELECT rowid FROM '
        'headwater_cache ORDER BY validated_at DESC LIMIT -1 OFFSET ?)',
        [maxEntries],
      );
    }),
  );
}
