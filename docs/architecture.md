# Architecture

The [original spec](archive/original-spec.md) is the requirements source. This
page and the [ADRs](adr/) override it where they differ.

## Layers

| Package | Depends on | Owns |
|---|---|---|
| `headwater_core` | `meta` | Scope, keys, clock, cancellation, snapshots, failures, observer, codecs, contracts for storage, records and live sources |
| `headwater` | core | Client, queries, scheduler, retries, writes, memory cache, order of disk work |
| `headwater_entities` | core | Shared records, which version wins, indexes |
| `headwater_realtime` | `headwater` | Live topics, recovery, buffers, shared sockets |
| `headwater_sync` | `headwater` | Outbox, commands, groups, conflicts, reading changes |
| `headwater_protocol` | `headwater`, `headwater_dio`, `headwater_realtime`, `headwater_sync` | The protocol's client: requests, results, hints |
| `headwater_server` | `shelf`, `postgres`, `crypto` | The server in Dart: writes, changes, receipts, hints |
| `headwater_conformance` | `args` | Checks for a server in any language |
| `headwater_devtools` | `headwater` | Recorder, reports, answers for DevTools |
| `headwater_tracelens` | core, `tracelens` | Spans in TraceLens |
| `headwater_dio` | core, `dio`, `http_parser` | HTTP requests, cache headers, failure mapping |
| `headwater_drift` | core, `drift` | Cache tables, sync tables, connection to an app's tables |
| `headwater_flutter` | `headwater`, `headwater_realtime`, Flutter | Client scope, builders, paged list, app lifecycle |
| `headwater_testing` | core, `test` | Fake sources, observer, store, adapter suites |

The Flutter apps in `examples` are outside the workspace, because they need a
newer Flutter. They resolve their own dependencies, like a user's app.
`benchmarks` is in the workspace and is never published. `devtools_extension` is
the source of the tab in DevTools. It is outside the workspace for the same
reason, and its compiled form is a part of `headwater_devtools`.

`protocol/v1` holds the messages and fixtures that clients and servers share.
`server/node` is a server in TypeScript with its own lock file. Nothing in
`packages` depends on either, only tests do. `headwater_conformance` holds a copy of
the fixtures, which `tool/fixtures.dart` writes.

Adapters depend on core only. `tool/src/boundaries.dart` holds the allowed
dependencies.

## How a read stays correct

- All state for one key in one scope lives in one entry. Changes to it are
  synchronous, so they cannot interleave.
- A request is registered before any asynchronous work. Later readers join it.
- A request may change its entry only while it is still the entry's current job.
  Invalidating, evicting, superseding, changing scope and closing all replace or
  clear that job. This is the single fence against late results.
- Waiting reads belong to the entry, not to the request, so they carry over to a
  replacement.
- User code never runs inside a state change. Fetchers start on a later
  microtask, stream events and futures complete asynchronously, and observers
  are called from a microtask. The exceptions are the pure functions of records
  and edits, see ADR 6.
- An entry has at most one timer. When it fires it checks the real age again.
- Age is the larger of monotonic and wall-clock time, because phones can stop
  the monotonic clock while asleep. A wall clock moved back cannot renew data.

## How a topic stays correct

- All state for one topic in one scope lives in one session, with the same rules:
  changes are synchronous, and signals from a connection that is no longer the
  session's current link are ignored.
- The connection carries signals, the session decides order and recovery, `apply`
  changes the value, and one timer decides when listeners hear about it. See
  [ADR 7](adr/0007-live-topics.md).
- The hub is attached to the client as a `ClientExtension`. `changeScope` ends all
  sessions before it does anything else.

## How a write stays correct

- An entry in the outbox is one operation or one group, with one ID that never
  changes. It is saved with its preview in one transaction before `add`
  completes.
- Each record keeps what the server accepted, and what is shown: the accepted
  data with all unanswered writes on top. Every change of either works out the
  shown data again.
- A pulled page and its cursor are saved in one transaction, which also checks
  that the cursor is still the one the page was asked for with.
- A worker reserves an entry before it sends it. An answer counts only while the
  reservation is still the worker's own.
- Nothing is repeated unless the server can recognize it, or it surely never
  left the device. See [ADR 8](adr/0008-offline-writes.md).

## How a server stays correct

- All writes of one partition take one lock. So changes become visible in the
  order of their positions, and a write that arrives twice finds its receipt.
- Records, the list of changes and the receipt are saved in one transaction. If
  nobody knows whether it was saved, the device is told so.
- The list of changes names records, not their data. A page has the newest data,
  and all of the reader's own writes that this data contains.
- What a user may see is decided for each answer, also for an old receipt. See
  [ADR 10](adr/0010-sync-protocol.md).
- Both servers have the same tables, digests and cursors, so they can share a
  database. See [ADR 11](adr/0011-dart-server-and-conformance.md).

## How diagnostics stay private

- An event has only numbers, fixed words, and names from the code. There is no
  field that could hold a key, a scope, a value or error text.
- The client describes itself with `inspect`, under the same rule. The other
  packages add their part through `Inspectable`.
- `privacy_test.dart` in `headwater_devtools` puts one secret in everything that
  is private and searches all outputs for it. Extend it when you add a field.

## Inside the client

`client.dart` is one library with these parts:

| Part | Owns |
|---|---|
| `entry.dart` | State, readers, watchers and the timer of one key |
| `execution.dart` | One request with its deadline, retries and cancellation |
| `scheduler.dart` | Slots and the waiting queue, for reads and for writes |
| `disk.dart` | Calls to the store, one at a time, with a time limit |
| `session.dart` | Signing in again, once per scope. Saves to an app's records |
| `batch.dart` | Combining items into one request |
| `mutation.dart` | Writes, lanes and outcomes |
| `edit.dart` | Changes to one query while a write runs |
| `pages.dart` | The window of pages of a long list |
| `extension.dart` | The hook for packages that follow the client |
| `inspect.dart` | What the client holds, for tools |

A fetcher that reads another query is recognized by its zone. That link is used
to free its slot while it waits, and to find queries that wait for each other.

## Known limits

- A cycle that passes through a batch is not detected. The deadline ends it.
- Items in a batch are not counted in `maxWaiting`.
- Using the client inside `onUnauthenticated` waits until the deadline.
- Invalidating faster than a request completes shows each result as stale and
  loads without a pause until it stops.

## Decisions

- [ADR 2](adr/0002-spec-corrections.md): corrections to the spec
- [ADR 3](adr/0003-operation-model.md): commands and atomic groups
- [ADR 4](adr/0004-requests-and-writes.md): how requests run and writes end
- [ADR 5](adr/0005-disk-and-app-database.md): saving on disk
- [ADR 6](adr/0006-records-edits-and-pages.md): shared records, edits and pages
- [ADR 7](adr/0007-live-topics.md): live topics, recovery and buffers
- [ADR 8](adr/0008-offline-writes.md): offline writes and conflicts
- [ADR 9](adr/0009-diagnostics-and-adaptive-policies.md): events, DevTools and
  adaptive policies
- [ADR 10](adr/0010-sync-protocol.md): the sync protocol and the Node.js server
- [ADR 11](adr/0011-dart-server-and-conformance.md): the Dart server and the
  conformance runner
