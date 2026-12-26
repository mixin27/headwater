# Architecture

The [original spec](archive/original-spec.md) is the requirements source. This
page and the [ADRs](adr/) override it where they differ.

## Layers

| Package | Depends on | Owns |
|---|---|---|
| `headwater_core` | `meta` | Scope, keys, clock, cancellation, snapshots, failures, observer. Later also storage contracts |
| `headwater` | core | Client, queries, shared requests, memory cache |

Later adapters depend on core only. `tool/src/boundaries.dart` holds the allowed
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
  are called from a microtask.
- An entry has at most one timer. When it fires it checks the real age again.
- Age is the larger of monotonic and wall-clock time, because phones can stop
  the monotonic clock while asleep. A wall clock moved back cannot renew data.

## Corrections to the spec

See [ADR 2](adr/0002-spec-corrections.md) and
[ADR 3](adr/0003-operation-model.md).
