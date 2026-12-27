# Architecture

The [original spec](archive/original-spec.md) is the requirements source. This
page and the [ADRs](adr/) override it where they differ.

## Layers

| Package | Depends on | Owns |
|---|---|---|
| `headwater_core` | `meta` | Scope, keys, clock, cancellation, snapshots, failures, observer, codecs, contracts for storage and records |
| `headwater` | core | Client, queries, scheduler, retries, writes, memory cache, order of disk work |
| `headwater_entities` | core | Shared records, which version wins, indexes |
| `headwater_dio` | core, `dio`, `http_parser` | HTTP requests, cache headers, failure mapping |
| `headwater_drift` | core, `drift` | Cache tables, connection to an app's tables |
| `headwater_flutter` | `headwater`, Flutter | Client scope, builders, paged list, app lifecycle |
| `headwater_testing` | core, `test` | Fake source, observer, store, adapter suites |

`examples/feed` and `examples/offline_catalog` are outside the workspace, because
they need a newer Flutter. They resolve their own dependencies, like a user's app.
`benchmarks` is in the workspace and is never published.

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

A fetcher that reads another query is recognized by its zone. That link is used
to free its slot while it waits, and to find queries that wait for each other.

## Known limits

- A cycle that passes through a batch is not detected. The deadline ends it.
- Items in a batch are not counted in `maxWaiting`.
- Using the client inside `onUnauthenticated` waits until the deadline.
- Invalidating faster than a request completes keeps restarting it.

## Decisions

- [ADR 2](adr/0002-spec-corrections.md): corrections to the spec
- [ADR 3](adr/0003-operation-model.md): commands and atomic groups
- [ADR 4](adr/0004-requests-and-writes.md): how requests run and writes end
- [ADR 5](adr/0005-disk-and-app-database.md): saving on disk
- [ADR 6](adr/0006-records-edits-and-pages.md): shared records, edits and pages
