@TestOn('browser')
library;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/wasm.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_testing/store_contract.dart';
import 'package:headwater_testing/sync_store_contract.dart';
import 'package:test/test.dart';

var _databases = 0;

Future<HeadwaterDatabase> _open([String? name]) async {
  final result = await WasmDatabase.open(
    databaseName: name ?? 'test${_databases++}',
    sqlite3Uri: Uri.base.resolve('../build/web_files/sqlite3.wasm'),
    driftWorkerUri: Uri.base.resolve('../build/web_files/drift_worker.js'),
  );
  // The result would mean little if nothing was saved.
  expect(
    result.chosenImplementation,
    isNot(WasmStorageImplementation.inMemory),
  );
  return HeadwaterDatabase(result.resolvedExecutor);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() => spawnHybridUri('support/web_files.dart').stream.first);

  group('cache', () {
    testCacheStore(() async {
      final database = await _open();
      addTearDown(database.close);
      return DriftCacheStore(database);
    });
  });

  group('sync', () {
    testSyncStore(() async {
      final database = await _open();
      addTearDown(database.close);
      return DriftSyncStore(database);
    });
  });

  test('keeps what was saved after the database was closed', () async {
    final query = DataQuery<String>(
      key: QueryKey(['item']),
      fetcher: (_) => 'from the server',
      codec: JsonValueCodec(
        schema: 'text',
        toJson: (value) => value,
        fromJson: (json) => json! as String,
      ),
    );
    Future<String> read(ReadMode? mode) async {
      final database = await _open('kept');
      final client = DataClient(
        config: ClientConfig(store: DriftCacheStore(database)),
      );
      final value = await client.fetch(query, mode: mode);
      await client.close();
      await database.close();
      return value;
    }

    await read(null);

    expect(await read(ReadMode.cacheOnly), 'from the server');
  });
}
