# headwater_drift

Saves [headwater](https://pub.dev/packages/headwater) data on disk with
[Drift](https://pub.dev/packages/drift), so your app shows it after a restart,
with or without a connection.

There are two ways, and you can use both in one database:

| | `DriftCacheStore` | `DriftRecords` |
|---|---|---|
| Keeps | A copy of each value | The value, in your own tables |
| You write | A codec | Queries to read and save |
| Good for | Settings, reports, search results | Data your app also edits or joins |
| Expires | Yes, at `maxAge` | No |

## Keeping copies

```dart
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';

final client = DataClient(
  config: ClientConfig(store: DriftCacheStore(database)),
);

final settings = DataQuery<Settings>(
  key: QueryKey(['settings']),
  fetcher: (context) => api.settings(),
  codec: JsonValueCodec(
    schema: 'settings',
    toJson: (settings) => settings.toJson(),
    fromJson: Settings.fromJson,
  ),
);
```

`database` can be your app's Drift database. The store creates its own tables,
whose names start with `headwater_`. You do not need to add them to your
database class, change your schema version or write a migration.

No Drift database? Use a separate one:

```dart
final database = HeadwaterDatabase(driftDatabase(name: 'cache'));
```

`driftDatabase` comes from
[drift_flutter](https://pub.dev/packages/drift_flutter).

The store keeps up to 1000 values. Change that with `maxEntries`.

## Using your own tables

```dart
final products = DataQuery<List<Product>>(
  key: QueryKey(['products']),
  fetcher: (context) => api.products(),
  owner: DriftRecords(
    database,
    updates: TableUpdateQuery.onTable(database.products),
    read: (scope) => database.productsOf(scope.tenant),
    save: (scope, products) => database.saveProducts(scope.tenant, products),
  ),
);
```

A loaded value is saved in one transaction and then read back, so the screen
always shows what is in the table. Changes your app commits show up too, without
a request.

- Use the scope in your queries to keep each user's rows apart.
- headwater never deletes your rows. When a user signs out, await
  `client.changeScope(...)`, then delete them.
- Return `null` from `read` when there are no rows, if you want to show a loading
  state before the first load.

## Keeping unsent writes

`DriftSyncStore` keeps the records and unsent writes of
[headwater_sync](https://pub.dev/packages/headwater_sync), in your app's database
or a separate one. It creates its own tables too.

Unlike a cache, this data exists nowhere else. Never delete that database to free
space. If the tables were made by a newer version of this package, the store
refuses to open them and leaves them as they are.

## Good to know

- Await the client outside of `database.transaction`. Inside, the two wait for
  each other until a time limit ends it.
- If several connections use the file, set SQLite's `busy_timeout`, so that they
  wait for each other.
- Drift does not see changes made by another connection. Call
  `database.notifyUpdates` after them.
- Close the client first, then the database. The store does not close it.
- Data is not encrypted. Open the database with an encrypted executor if you
  need that.
- `validateDatabaseSchema(validateDropped: true)` reports headwater's tables. The
  default setting accepts them.

## Platforms

Tested on the Dart VM, iOS, Android, macOS, and in Chrome with `WasmDatabase`. It
has no platform code of its own, so it should work wherever Drift does. See
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
