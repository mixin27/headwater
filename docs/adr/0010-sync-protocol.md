# ADR 10: The sync protocol and the Node.js server

Status: accepted, 2026-12-27.

The rules are in `protocol/v1/README.md`. This page says why, and where it differs
from section 10 of the spec.

## Differences from the spec

| Spec | Version 1 | Why |
|---|---|---|
| `create`, `patch` and `delete` operations | Named operations with an input, in groups | ADR 3. Edits of records are one such operation |
| The ID belongs to an operation | It belongs to a write | ADR 8. Otherwise a server could remember half a group |
| `GET /snapshot` and `GET /pull` | One endpoint. Without a cursor it reads from the start | The engine has one cursor. A client cannot forget to catch up |
| `POST /receipts` | Left out | Sending the write again asks the same question, and is safe |
| 409 if an ID comes with other content | `rejected` with `id_reused` for that write | One bad write must not stop the 49 others |
| The client negotiates limits | Fixed minimums: 30 days, 50 writes, 100 operations, 1 MiB | A till must work without having asked. A client that assumes 30 days at a server that keeps 7 sells twice |
| The epoch is a field | It is inside the cursor | The client cannot do anything with it except start again |
| A field can be removed or `null` | Not told apart | `RecordEdits` cannot either |

Added: the result `unknown`, for a transaction whose end nobody knows, and
`writes`, without which a device would show a sale twice after a lost answer.

## Server

- One lock for each partition instead of a sequence. With a sequence, a
  transaction with a lower number can become visible later, and readers skip it.
  The cost: a shop's writes run one after the other. Partitions do not wait for
  each other.
- The list of changes holds no data, so a product that is sold 1,000 times is
  stored once. The price is that a page can hold data that is newer than its
  cursor. `writes` then names those writes too, and the next page repeats the
  record.
- `writes` holds only those of the asking user. Others can do nothing with them.
- A page never divides a write, so a sale and its stock arrive together.
- Refusals and conflicts are remembered as well. Otherwise a delayed duplicate
  could be accepted after the device was told that the sale failed.
- Revisions survive the removal of a record. When removed records are dropped, the
  partition keeps the highest revision, and new records start above it.
- Access is checked before a write is applied, but not before a receipt is
  returned: "forbidden" would be a lie about a sale that was made. The records in
  it are filtered.
- No runtime dependencies. `pg` is described by a small interface, so any version
  works.
- It is named `headwater-server`, because `headwater` is taken on npm by an
  unrelated package.

## Client

- `headwater_protocol` uses Dio, because telling "never sent" from "may have
  arrived" needs what `headwater_dio` knows about it.
- Only an answer in the form of the protocol can refuse a write. Everything else
  counts as unclear and is sent again.
- Hints carry no data. Data has one way to a device, and that way knows about
  order and access.
- The engine changed: if the server cannot take one write now, only that write
  waits. Before, new sales waited with it for up to two minutes.

- `headwater_dio` changed: Dio reports a reset connection, or one that ends in the
  middle of an answer, as `unknown`. That now counts as interrupted. Before, it
  counted as an error of the source, and after five attempts a sale waited for a
  person. The crash test found it.

## Not solved

- One partition for each session. An operation cannot change two partitions.
- A hidden record's ID and revision are visible.
- A receipt keeps a copy of the changed records for 30 days.
- After a backup is restored, writes that were confirmed since are lost.
- In a browser there are no hints, because Dio does not stream there.
- Nothing limits how many streams or requests a user opens. That belongs in front
  of the server.
