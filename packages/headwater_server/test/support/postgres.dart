import 'dart:io';
import 'dart:math';

import 'package:headwater_server/postgres.dart';
import 'package:postgres/postgres.dart';

/// The server to test with. Its user must be able to create databases.
final databaseUrl = Platform.environment['HEADWATER_TEST_DATABASE'];

/// A database of its own, so that tests can run at the same time. A schema is not
/// enough, because all schemas of a database hear the same hints.
final class TestDatabase {
  TestDatabase._(this.name, this._admin, this._endpoint);

  static Future<TestDatabase> open([String? wanted]) async {
    final uri = Uri.parse(databaseUrl!);
    final [user, password] = uri.userInfo.split(':');
    final name =
        wanted ?? 'headwater_${Random().nextInt(1 << 32)}_${pid.toString()}';
    Endpoint endpointOf(String database) => Endpoint(
      host: uri.host,
      port: uri.port,
      database: database,
      username: user,
      password: password,
    );
    final admin = endpointOf(uri.pathSegments.single);
    final database = TestDatabase._(name, admin, endpointOf(name));
    try {
      await _administer(admin, 'CREATE DATABASE $name');
    } on ServerException catch (error) {
      // It exists already if this process replaces one that was killed.
      if (error.code != '42P04') rethrow;
    }
    await database.store.createTables();
    return database;
  }

  final String name;
  final Endpoint _admin;
  final Endpoint _endpoint;
  late final Pool<Object?> pool = newPool();
  late final PostgresStore store = newStore(pool);

  static Future<void> _administer(Endpoint admin, String sql) async {
    final connection = await Connection.open(
      admin,
      settings: const ConnectionSettings(sslMode: SslMode.disable),
    );
    try {
      await connection.execute(sql);
    } finally {
      await connection.close();
    }
  }

  Pool<Object?> newPool() => Pool.withEndpoints([
    _endpoint,
  ], settings: PoolSettings(maxConnectionCount: 8, sslMode: SslMode.disable));

  /// Opens a connection that shows [name] in the list of PostgreSQL.
  Future<Connection> connect([String name = 'headwater']) => Connection.open(
    _endpoint,
    settings: ConnectionSettings(
      sslMode: SslMode.disable,
      applicationName: name,
    ),
  );

  PostgresStore newStore(Pool<Object?> pool, [String name = 'headwater']) =>
      PostgresStore(pool, connect: () => connect(name));

  Future<void> clear() => pool.execute(
    'TRUNCATE headwater_partitions, headwater_records, headwater_changes, '
    'headwater_receipts',
  );

  Future<void> close() async {
    await pool.close();
    await _administer(_admin, 'DROP DATABASE $name WITH (FORCE)');
  }
}
