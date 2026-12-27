# headwater-server

The server for apps that use
[headwater_sync](https://github.com/mixin27/headwater/tree/main/packages/headwater_sync).
Devices send what they did without a connection, and read what changed. This
package makes sure that each write happens once, even if a device sends it five
times and the server crashes in between.

You say what devices may do. Nothing in your database is exposed by itself.

```ts
import { createServer } from 'node:http';
import pg from 'pg';
import { nodeHandler, SyncServer, type Operation, type Session } from 'headwater-server';
import { PostgresStore } from 'headwater-server/postgres';

type Db = pg.PoolClient;
type Sale = { product: string; count: number };

const sell: Operation<Session, Db, Sale> = {
  parse: (input) => saleSchema.parse(input),
  async run({ product, count }, write) {
    const value = await write.get('products', product);
    if (!value) return write.refuse('no_product');
    const stock = (value.stock as number) - count;
    if (stock < 0) write.refuse('sold_out');
    write.put('products', product, { ...value, stock });
  },
};

const store = new PostgresStore<Db>(new pg.Pool({ connectionString }));
await store.createTables();

const sync = new SyncServer<Session, Db>({
  store,
  authenticate: async (request) => {
    const user = await userOf(request.headers.get('authorization'));
    return user && { partition: user.shopId, principal: user.id };
  },
  feeds: { shop: { collections: ['products'] } },
  operations: { sell },
});

createServer(nodeHandler(sync)).listen(8080);
```

It needs Node.js 22 or later, and has no dependencies. `PostgresStore` needs
PostgreSQL 13 or later and the package `pg`.

In the app, use
[headwater_protocol](https://github.com/mixin27/headwater/tree/main/packages/headwater_protocol)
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

```ts
'products.edit': recordEdits<Session, Db>({
  collection: 'products',
  fields: ['name', 'price'],
  mayEdit: (session) => isManager(session),
  check: (value, before, write) => {
    if ((value.price as number) < 0) write.refuse('bad_price');
  },
}),
```

When the input changes, list the versions that you still accept in `versions`.
Devices can hold old writes for weeks.

## Your own tables

`write.db` is the PostgreSQL client of the transaction. What you change with it is
saved together with the write, or not at all:

```ts
await write.db.query('INSERT INTO sales (id, amount) VALUES ($1, $2)', [write.id, amount]);
```

Do not commit or roll back with it, and send emails only after the write is saved.

Changes that do not come from a device go through `sync.change`, so that devices
hear of them. Devices do not see what you write to your tables in another way.

```ts
await sync.change(shopId, async (changes) => {
  await changes.db.query('UPDATE products SET price = $1 WHERE id = $2', [120, '7']);
  changes.put('products', '7', { ...(await changes.get('products', '7')), price: 120 });
});
```

## What users can see

A feed has `mayRead`, and `view` to hide fields or records:

```ts
feeds: {
  shop: {
    collections: ['products', 'sales'],
    view: ({ value }, session) => (isManager(session) ? value : withoutCost(value)),
  },
},
```

A device learns that a hidden record exists and was changed. Use another partition
if that is too much.

## Running it

- Call `sync.prune()` once a day. It drops receipts after 30 days, and old
  changes. A device that was away for longer reads everything again.
- Run as many servers as you like on one database. They tell each other about
  changes with `LISTEN`, for which each one keeps a connection. A pooler that
  shares connections between transactions, such as PgBouncer in that mode, does
  not pass this on.
- The tables are the same as those of
  [headwater_server](https://github.com/mixin27/headwater/tree/main/packages/headwater_server)
  for Dart. Both can work on one database, also at the same time.
- Allow long responses for `/sync/v1/subscribe` in your proxy, and limit how many
  requests a user can make there.
- After you restore a backup, call `store.resetAfterRestore()` before devices
  connect. They then read everything again. Writes that were confirmed after the
  backup are lost: devices do not send them again.
- Call `sync.close()` before the process ends.
- Unexpected errors go to `onError`. They can hold private data.

## Other frameworks

`nodeHandler(sync)` also works with Express: `app.use(nodeHandler(sync))`. For
frameworks with the standard `Request` and `Response`, use
`sync.handle(request)`. It returns `null` for other paths.

If a web app on another domain uses it, answer its `OPTIONS` requests before this
handler.

## Tests and other databases

`headwater-server/testing` has a `MemoryStore`. To use another database, implement
`SyncStore`. The messages are described in the
[protocol](https://github.com/mixin27/headwater/tree/main/protocol/v1).

## Try it

```bash
cd server/node
npm run example
```

Then sell something with the
[example of the Dart package](https://github.com/mixin27/headwater/tree/main/packages/headwater_protocol/example).

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
