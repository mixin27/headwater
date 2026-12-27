# ADR 5: Saving on disk, and an app's own database

Status: accepted, 2026-12-26.

## The spike

Question: can our tables join an app's own Drift database, with the app's
migrations and transactions? Tested with Drift 2.36.0 in a scratch app.

| | App includes our tables with code generation | We create our tables with plain SQL |
|---|---|---|
| App's schema version | Must rise whenever our tables change | Not affected |
| Existing app database | Needs a migration by the app | Works |
| Result | With the standard builder, including a `.drift` file from our package generated no table. Not pursued, because of the two rows above | Works, also in a background isolate |
| `validateDatabaseSchema()` | | Passes. Fails with `validateDropped: true` |
| Transactions | | Rolls back with the app's transaction |

Decision: plain SQL, tables named `headwater_*`, and our own version number in
`headwater_meta`. Another version of the cache tables is dropped and made again.
That is allowed only for the cache. Durable tables will need real migrations.

The spike also showed that rolling back is a problem. If the first use happens
in a transaction of the app that fails, our tables vanish while we believe they
exist. Drift finds its transaction through the zone, so all our work runs in the
zone where the store was created.

## Two ways to save

- **Copies** (`CacheStore`, `codec`): disposable, one row for each value. Damaged
  or unknown data is removed and loaded again.
- **Records** (`RecordOwner`, `owner`): the app's tables are the truth. A loaded
  value is saved in a transaction, read back, and only then shown. The client
  never deletes records, and `maxAge` does not apply to them. When a value was
  last confirmed is not saved, so records count as stale after a restart.

A query has one or the other, never both.

## Order

- Each store call is queued in the same step as the change it belongs to, and
  calls run one at a time. A late write cannot undo a removal or a purge.
- While a value is read from disk, no request for it starts. Requests can then
  confirm the saved value, and a slow disk read cannot replace a newer result.
- If a new value is not saved, the older copy is removed. Otherwise it would come
  back after a restart. A random test found this.
- A disk that takes longer than `storeTimeout` is skipped, not waited for.
- The Drift store tries again for up to five seconds while another connection holds
  the database. All of its calls can run twice.
- `changeScope` completes when the disk is purged, and fails if it may not be.

## Not solved

- Two clients, isolates or browser tabs that share a store are not coordinated.
- If the app is killed between a write reaching the server and its reply, a saved
  value counts as fresh until its stale time ends.
- A removal that fails on disk is only reported as an event.
- Unrelated changes to an app's table read the query's records again.
