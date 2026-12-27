# headwater_server

The server for apps that use
[headwater_sync](https://pub.dev/packages/headwater_sync), as a handler for
[shelf](https://pub.dev/packages/shelf). Devices send what they did without a
connection, and read what changed. This package makes sure that each write
happens once, even if a device sends it five times and the server crashes in
between.

You say what devices may do. Nothing in your database is exposed by itself.

```dart
import 'package:headwater_server/headwater_server.dart';
import 'package:headwater_server/postgres.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

final sell = ServerOperation<SyncSession, Session, Sale>(
  parse: (input, _) => Sale.fromJson(input),
  run: (sale, write) async {
    final product = await write.get('products', sale.product);
    if (product == null) write.refuse('no_product');
    final stock = (product['stock']! as int) - sale.count;
    if (stock < 0) write.refuse('sold_out');
    write.put('products', sale.product, {...product, 'stock': stock});
  },
);

final store = PostgresStore(
  Pool.withUrl(url),
  connect: () => Connection.openFromUrl(url),
);
await store.createTables();

final sync = SyncServer<SyncSession, Session>(
  store: store,
  authenticate: (request) async {
    final user = await userOf(request.headers['authorization']);
    if (user == null) return null;
    return SyncSession(partition: user.shopId, principal: user.id);
  },
  feeds: const {
    'shop': ServerFeed(collections: {'products'}),
  },
  operations: {'sell': sell},
);

await shelf_io.serve(sync.handler, 'localhost', 8080);
```

In the app, use [headwater_protocol](https://pub.dev/packages/headwater_protocol)
with the address `https://example.com/sync`.

## Sessions

`authenticate` decides everything about access, so take its answer only from
checked credentials.

- `partition` is whose data it is, such as a shop. Users with the same one share
  their records. Writes of one partition run one after the other, so do not put
  all customers into one.
- `principal` is the user. A write is recognized for each user.
- `access` must change when the user may see other records than before. Their
  devices then read everything again. The name of a role often is enough.

Extend `SyncSession` to have more in it, such as the role itself.

## Operations

- `parse` checks the input. If it throws, the write is refused.
- `mayRun` says whether this user may do it. Without it, everyone who is signed in
  may.
- `run` changes records with `write.put` and `write.remove`. `write.refuse(code)`
  undoes the whole write, and the device shows the code. Any other error undoes it
  too, and the device tries again later.

An operation should say what happened, "sell 2", not the result, "the stock is
8". For forms, `recordEdits` takes the edits that `RecordEdits` sends, and reports
a conflict if someone else changed the record:

```dart
'products.edit': recordEdits<ShopSession, Session>(
  collection: 'products',
  fields: {'name', 'price'},
  mayEdit: (session, _) => session.isManager,
  check: (value, before, write) {
    if ((value['price']! as int) < 0) write.refuse('bad_price');
    return value;
  },
),
```

When the input changes, list the versions that you still accept in `versions`.
Devices can hold old writes for weeks.

## Your own tables

`write.db` is the transaction in PostgreSQL. What you change with it is saved
together with the write, or not at all:

```dart
await write.db.execute(
  r'INSERT INTO sales (id, amount) VALUES ($1, $2)',
  parameters: [write.id, amount],
);
```

Do not commit or roll back with it, and send emails only after the write is saved.

Changes that do not come from a device go through `sync.change`, so that devices
hear of them. Devices do not see what you write to your tables in another way.

```dart
await sync.change(shopId, (changes) async {
  final product = await changes.get('products', '7');
  changes.put('products', '7', {...?product, 'price': 120});
});
```

## What users can see

A feed has `mayRead`, and `view` to hide fields or records:

```dart
'shop': ServerFeed<ShopSession>(
  collections: {'products', 'sales'},
  view: (record, value, session) =>
      session.isManager ? value : ({...value}..remove('cost')),
),
```

A device learns that a hidden record exists and was changed. Use another partition
if that is too much.

## Running it

- Call `sync.prune()` once a day. It drops receipts after 30 days, and old
  changes. A device that was away for longer reads everything again.
- Run as many servers as you like on one database. They tell each other about
  changes with `LISTEN`, for which each one keeps the connection that `connect`
  opens. A pooler that shares connections between transactions does not pass this
  on, so let `connect` go around it.
- The tables are the same as those of
  [headwater-server](https://github.com/mixin27/headwater/tree/main/server/node)
  for Node.js. Both can work on one database, also at the same time.
- Allow long responses for `/sync/v1/subscribe` in your proxy, and limit how many
  requests a user can make there.
- After you restore a backup, call `store.resetAfterRestore()` before devices
  connect. They then read everything again. Writes that were confirmed after the
  backup are lost: devices do not send them again.
- Call `sync.close()` before the process ends.
- Unexpected errors go to `onError`. They can hold private data.

## With other handlers

`sync.handler` answers with 404 for other paths. To put it in front of your own
handler, use `sync.middleware`:

```dart
final handler = const Pipeline()
    .addMiddleware(logRequests())
    .addMiddleware(sync.middleware)
    .addHandler(router.call);
```

If a web app on another domain uses it, answer its `OPTIONS` requests before this
handler.

## Tests and other databases

`package:headwater_server/testing.dart` has a `MemoryStore`. To use another
database, implement `SyncStore`. The messages are described in the
[protocol](https://github.com/mixin27/headwater/tree/main/protocol/v1).

## Try it

```bash
cd packages/headwater_server
dart run example/shop.dart
```

Then sell something with the
[example of the client](https://github.com/mixin27/headwater/tree/main/packages/headwater_protocol/example).

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
