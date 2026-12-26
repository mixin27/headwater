# ADR 2: Corrections to the original spec

Status: accepted, 2026-12-26

| # | Problem in the spec | Decision |
|---|---|---|
| 1 | `Query` clashes with Drift and `CancelToken` with Dio | `DataQuery`, `InfiniteDataQuery`, `CancelSignal` |
| 2 | No API advances the session on logout | `DataClient.changeScope(scope, purge: true)` |
| 3 | Waiting callers are undefined when a request is invalidated | They move to one replacement request |
| 4 | Storage contracts are assigned to both core and sync | `DurableSyncStore` will live in core |
| 5 | Revisions are opaque, but clients must order them | Protocol v1 revisions are ordered decimal integers sent as strings. Cursors stay opaque |
| 6 | Dart cannot measure object size | Limit by count. Limit by bytes only with a size estimate from the query |
| 7 | T12 needs live events before they exist | M4 uses a scripted echo, M5 the full case |
| 8 | Core tests and the testing package would depend on each other | `FakeClock` lives in `package:headwater_core/testing.dart` |

Smaller choices made while building M1:

- Queries with equal keys may differ in fetcher and policy. The last one used
  applies. A query without a policy keeps the one in use.
- `1` and `1.0` are the same key, because they are the same value on the web.
  Whole numbers above 2^53 - 1 and `DateTime` are rejected.
- Invalidating before the fetcher was called does not restart the request, since
  it cannot have read old data.
- A value that turns stale while watched is reported but not refetched. One that
  passes its maximum age while watched is refetched once.
- `close` does not wait for fetchers that ignore cancellation.
- Clearing cached data after 401 and 403 responses, tags, the other read modes
  and `prefetch` are left to M2.
