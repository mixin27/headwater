# headwater_sync

Offline writes for [headwater](https://pub.dev/packages/headwater). A sale made
without a connection is saved on the device, shows at once, is still there after
a crash, and reaches the server once.

```dart
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_sync/headwater_sync.dart';

final products = SyncCollection<Product>(
  name: 'products',
  id: (product) => product.id,
  toJson: (product) => product.toJson(),
  fromJson: Product.fromJson,
);

final sell = SyncOperation<Sale>(
  name: 'sell',
  toJson: (sale) => sale.toJson(),
  fromJson: Sale.fromJson,
  inOrder: false, // sales can be sent in any order
  changes: (sale) => [
    products.patch(
      sale.productId,
      (product) => product.copyWith(stock: product.stock - sale.count),
    ),
  ],
);

final client = DataClient();
final sync = SyncEngine(
  client,
  store: DriftSyncStore(database),
  backend: SyncBackend(
    send: (entry, context) => api.send(entry.id, entry.operations),
    pull: (feed, cursor, context) => api.changes(feed, cursor),
    remembersFor: const Duration(days: 30),
    acceptsGroups: true,
  ),
  collections: [products],
  operations: [sell],
  feeds: [
    SyncFeed('shop', collections: {'products'}),
  ],
);

// Completes when the sale is safe on the device.
await sync.add(sell, Sale(productId: '7', count: 2));

sync.watchAll(products).listen(render);
sync.watchStatus().listen((status) => showUnsent(status.unsent));
```

Create one engine for each client. It sends when the app starts, after each
write, and on `client.revalidate()`. In Flutter, `sync.query(products)` works
with `QueryBuilder`.

## What to save: actions, not totals

Two tills that both set the stock from 10 to 9 lose a sale. So a `SyncOperation`
says what happened, "sell 2", and the server works out the result. `changes` is
the preview. It runs again whenever newer data arrives, so it must depend only on
its input and the record.

For forms, `RecordEdits` sends just the fields that changed:

```dart
final productEdits = RecordEdits(
  products,
  onConflict: OnConflict.mergeFields,
);

await sync.edit(productEdits, '7', (product) => product.copyWith(price: 1600));
```

Add `productEdits.operation` to the engine's `operations`.

Things that belong together go in a group. The server accepts all of it or
nothing:

```dart
await sync.addGroup([sell(sale), pay(payment)]);
```

Something that needs an earlier write names it: `sync.add(..., after: {id})`. If
that one is refused, this one is too.

## What your server has to do

This is for your own API. For a ready-made server, see
[headwater_protocol](https://pub.dev/packages/headwater_protocol).

| For | The server |
|---|---|
| No double sales | Remembers the result for each `entry.id`, and returns it again when the ID comes back. Set `remembersFor` to how long |
| Groups | Applies all operations of an entry in one transaction |
| Conflicts | Counts a revision up by one with each change of a record. If `entry.revisionOf(record)` is not the current one, it returns `SendConflict` with its version |
| Reading changes | Returns pages of changed and removed records with a cursor, and `PullPage.expired()` if the cursor is too old |

If your server does not work like that, an adapter can say so:

| The server | Return |
|---|---|
| Accepts a write, but changes the records later | `SendAccepted(isEffectPending: true)`, and name the write in `RemoteRecord.effectsOf` of the changed records |
| Saves a write in parts | `effectsOf` instead of `writes`, so that one part does not count as all of it |
| Refuses a whole request, for example from an old app | `SendPostponed('APP_TOO_OLD')` for each write. They stay, and `status.failure` has the code |
| Did only a part, and sending it again does not help | `SendUncertain('code')`. Someone has to check |

An effect that never arrives is waited for ten minutes. Then the server's data
counts. `SyncPolicy.maxEffectDelay` changes that.

It helps if `SendAccepted` holds the changed records, and if each record names the
writes it contains.

**Without `remembersFor`, nothing is sent twice.** If an answer gets lost, the
engine asks `lookUp` if there is one. Otherwise the write ends as `uncertain`, and
someone has to check.

## Where a write can be

| `OutboxStatus` | Meaning | You can |
|---|---|---|
| `waiting`, `sending` | On its way | `discard` it, unless it may have arrived |
| `confirmed` | The server has it | |
| `rejected` | The server refused it. Its change is no longer shown | `retry`, `replace` or `discard` |
| `conflict` | Someone else changed the record | `resolve`, or `replace` it with a third version |
| `uncertain` | It may have arrived | `settle` it after checking |

`watchOutbox` lists them, for a screen where people can decide. Finished writes
stay for seven days.

While everything is read for the first time, `status.downloads` says how many
records arrived.

`OnConflict` settles conflicts of edits without asking: `keepMine`, `keepTheirs`,
or `mergeFields` if both changed different fields. A record that someone removed
is never brought back without asking.

## If the connection or the app breaks

- `add` completes only after the write is on disk. If the disk is full, it throws
  a `StorageFailure`, so do not hand out a receipt.
- Time without a connection does not count. Waits between tries grow up to two
  minutes and end when the app comes back or on `syncNow()`.
- If the app is killed while sending, the write is sent again when its
  reservation ends, 45 seconds after it began. `sync.close()` avoids that wait.
- When a cursor is too old, everything is read again next to the old data and
  swapped at the end. Unsent writes stay.
- A server that keeps failing with errors such as 500 gets a write five times.
  Then it ends as `uncertain`. Lost connections do not count.

## Users

Writes belong to the scope they were made in and are never sent as someone else.
After `changeScope`, they wait until that user returns. Before you remove a user
for good, look at `sync.unfinished(scope)`, then call `sync.clear(scope)`. It
refuses while there are unsent writes, unless you say so.

If the session ended, `status.needsSignIn` is true and nothing is sent. Call
`client.revalidate()` after signing in.

## Your own tables

`SyncCollection.project` gets every changed record in the same transaction, to
copy it into a table that you query with Drift. Do not change those rows in
another way.

## Good to know

- Keep a `SyncOperation` that may still wait on a device. When its input changes,
  raise `version` and convert old input with `upgrade`.
- `inOrder: false` is right only if the order makes no difference.
- Await the engine outside of `database.transaction`.
- Several engines can share one database, for example with a background task.
  They never send the same write at the same time.
- Close the engine, then the client, then the database.
- Never delete the database to free space: it holds the unsent writes. It is not
  encrypted.
- Up to 10,000 writes can wait. Then `add` throws a `CapacityFailure`. Change this
  and the times with `SyncPolicy`.
- `package:headwater_testing` has a `MemorySyncStore` for tests.

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
