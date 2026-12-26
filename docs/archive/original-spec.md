# Dart and Flutter data infrastructure

**Implementation specification 1.0 · 26 December 2026 · For Codex, Claude Code and human maintainers**

**Status** — Approved product direction, proposed engineering defaults. This is the build specification. Package names, API signatures, protocol examples and benchmark targets are design inputs. None imply a published package, measured result or existing implementation.

Build a modular Dart ecosystem that lets an application show useful data quickly, keep it correct under concurrent updates and bound the cost of background work. A CLI should be able to share a single request. A Flutter market screen should be able to consume thousands of updates without rebuilding an entire list. An offline editor should recover an unsent edit after a process crash. All three should use the same client abstractions.

**Start here.** Put this file at the repository root. Give the agent the prompt in [section 1](#1-agent-handoff). Build one tested milestone at a time. The [release plan](#15-milestones-and-release-gates) defines the order and evidence. All stages belong to the project.

## Contents

| Build question | Section |
|---|---|
| How should the coding agent work? | [1. Agent handoff](#1-agent-handoff) |
| What is the product boundary? | [2. Product decisions](#2-product-decisions) |
| Which packages own which code? | [3. Workspace and dependencies](#3-workspace-and-dependencies) |
| Which state wins when sources disagree? | [4. Ownership and consistency](#4-ownership-and-consistency) |
| What do developers call? | [5. Public Dart API](#5-public-dart-api) |
| How are reads cached, retried and cancelled? | [6. Query execution](#6-query-execution) |
| How do large lists stay bounded? | [7. Entities and large datasets](#7-entities-and-large-datasets) |
| How does a live screen recover from gaps? | [8. Real-time processing](#8-real-time-processing) |
| How are edits preserved across crashes? | [9. Mutations and offline sync](#9-mutations-and-offline-sync) |
| What must a supporting backend implement? | [10. Optional sync protocol](#10-optional-sync-protocol) |
| How do apps integrate and render efficiently? | [11. Flutter and execution platforms](#11-flutter-and-execution-platforms) |
| How are storage and diagnostics kept safe? | [12. Storage and isolation](#12-storage-and-isolation) · [13. Observability](#13-observability) |
| How do we prove correctness and performance? | [14. Verification](#14-verification) · [15. Milestones and release gates](#15-milestones-and-release-gates) |
| What do we check before shipping? | [16. Delivery checklist](#16-delivery-checklist) · [17. Technical references](#17-technical-references) |

## 1. Agent handoff

Copy the following into Codex or Claude Code for the first run or a resumed session.

> Read Dart_Data_Ecosystem_Specification.md, applicable repository instructions and the current working tree. Treat this document as the product contract. Determine the earliest incomplete milestone using working code, tests and evidence. Implement that milestone in dependency order, starting with an executable end-to-end slice. Run the relevant checks and fix failures. Preserve unrelated changes. Record what passed, what was blocked, the exact commands and the next unfinished task in PROJECT_STATUS.md. Continue through the milestones within the authorized task and available environment. Keep packages independently usable. Do not claim unverified platform support, publish packages, deploy services or use real credentials. If a platform is unavailable, complete independent work and leave its gate open. Report the evidence and outstanding risks.

### Working agreement

1. Inspect before scaffolding. Record the installed stable Dart and Flutter versions, supported targets, existing conventions and dependencies. Keep existing compatible structure. Pin a reproducible CI toolchain and test the declared minimum SDK.
2. Maintain one progress ledger with milestone ID, item, status, evidence path or command, unsatisfied gate and next action. This file remains the requirements source. Use brief architecture decision records only for material deviations or irreversible API choices.
3. Build failing regression tests for races before changing concurrency code. Prefer a fake clock, controlled futures, scripted transports and seeded randomness. Avoid sleep-based assertions.
4. Keep a change small enough to test independently. Implement real examples against public exports. Public APIs require documentation, an error contract, lifecycle rules and tests. Stubs, empty adapters and unimplemented branches do not pass a gate.
5. Resolve routine implementation choices locally. Record changes to proposed defaults. Preserve the agreed product decisions unless the project owner requests a change. Avoid introducing a hosted dependency, a proprietary protocol requirement or a publish-time commitment.
6. When requirements conflict, prioritize user data integrity and account isolation, then correctness of results, bounded resource usage, API compatibility and finally throughput. Describe the tradeoff in the ledger.

### First run and resumption

For M0, resolve the workspace, compile an empty-dependency CLI that imports the core entrypoint and establish the fake clock and test runner. For M1, implement the following behavior before adding persistence. On later runs, read only the relevant contracts plus the invariants, current status and release gates before making changes. For each report include completed IDs, modified packages, exact verification results, incomplete evidence, and the next test to implement.

### First executable slice

Create a pure Dart test with two independent consumers of the same scoped query. Hold the network future open. Assert one call. Cancel the first consumer, complete the request and verify the second receives the result. Read again within the freshness interval and verify zero extra calls. Advance a fake clock beyond freshness, attach another observer, fail the refresh and verify the old value remains with a refresh error. Dispose the client and assert zero active jobs, timers or subscriptions. This sequence is the first regression test for every later adapter.

## 2. Product decisions

| Area | Agreed direction |
|---|---|
| Audience | Flutter and standalone Dart developers across industries, including mobile, desktop, web, CLI and server users |
| Adoption | A unified client with independently installable capabilities. Basic async queries need no schema, Flutter dependency, code generator, database or custom server |
| API | Both reusable query definitions and one-off imperative calls go through the same execution path |
| Application architecture | Compatible with BLoC, Riverpod, Provider, GetIt, repositories, simple streams and direct Dart calls. No mandatory state manager |
| Storage | Bounded memory by default. Optional persistence through a standard interface with Drift as the first official relational adapter |
| Data models | Response caching, optional normalized entities and database-backed observations, chosen per dataset |
| Networking | Existing async functions first. Optional HTTP client integrations, streams, WebSocket, SSE and polling |
| Offline | Offline reads, explicit queued writes, conflict handling and crash recovery, gated by actual backend capabilities |
| Sync | Custom adapters first. Later, an open versioned protocol and optional TypeScript/Node.js and Dart server SDKs |
| Monitoring | Built-in event interfaces, opt-in tools and an independent integration with the existing `tracelens` package |
| Distribution | Native Dart pub workspace, no Melos. Optional code generation may improve ergonomics after the manual API is complete |

**Name policy.** The pub.dev name `dataflow` is occupied. Use `project_data` as a private workspace prefix until a name is chosen. Set local package manifests to `publish_to: none`. Never imply availability. Before publication verify the full package family, publisher, repository and appropriate license with the owner. Do not rename, overwrite or fork TraceLens as part of this work.

**Boundaries.** This ecosystem manages client-side data access. It does not replace an application's database, authorization, payment rules, state management or backend. A cache hit is evidence of a previous result. Operations requiring current server truth must validate on the server. Background work is best effort while the runtime can execute. Do not promise continuous mobile background execution, automatic conflict-free merges or universal exactly-once delivery.

## 3. Workspace and dependencies

Use one repository. Create each package when its first feature and contract tests land. Logical names below use the private prefix. Paths under `packages/` are also the planned local package names.

| Package | Direct project dependencies | Owns |
|---|---|---|
| `project_data_core` | None | Scope, keys, clock, scheduler interfaces, cancellation, failures, codecs, revision types, storage and observer contracts |
| `project_data` | Core | Public client, queries, ordinary mutations, bounded memory cache, scheduler, polling, pagination and plugin registration. Re-export common core types |
| `project_data_entities` | Core | Normalization, typed IDs, projections, change sets and optimistic overlays |
| `project_data_realtime` | Core | Topic sessions, sequence adapters, buffering, reconnect and delivery policies |
| `project_data_sync` | Core | Durable operations, dependencies, checkpoints, conflict and sync coordinator interfaces |
| `project_data_drift` | Core, Drift | Cache and durable-store adapters, migrations, database change integration |
| `project_data_dio` | Core, Dio | Cancellation, timeout, conditional request and response metadata mapping |
| `project_data_flutter` | Client, Flutter | Client scope, builders, selectors, visibility and lifecycle hooks |
| `project_data_testing` | Core | Virtual time, seeded workloads, fake connectors and reusable conformance suites |
| `project_data_devtools` | Observer contracts, Flutter tooling | Local inspection UI and development transport |
| `project_data_tracelens` | Core, verified TraceLens API | Optional bridge. Release only after compatibility tests |

Place WebSocket and SSE connectors behind the real-time source contract. Split their dependencies into small optional packages when platform constraints justify it. Keep the common client free of Flutter, database and concrete HTTP imports. Avoid `dart:io` in shared web paths. The composition root supplies each plugin through a narrow interface. No circular imports, package-internal imports across packages or global mutable singleton.

| Repository path | Required contents |
|---|---|
| `pubspec.yaml` | Explicit native workspace members and supported SDK constraints. Members declare workspace resolution. Keep one root lockfile for repository CI |
| `packages/*/lib/src/` | Private implementation. Export supported symbols from documented entrypoints |
| `examples/` | Standalone CLI, Flutter feed, synthetic live market, offline collaborative tasks and large searchable catalog |
| `benchmarks/` | Deterministic fixtures, runners, raw machine-readable results, comparison tool and environment descriptions |
| `protocol/` | Versioned schemas, state transitions, portable fixtures and conformance tests |
| `server/` | Later Node.js/TypeScript project with its own lockfile and Dart server package. Keep Node tooling outside Dart package execution |
| `tool/` | Cross-platform Dart runners for format, analysis, tests, dependency checks, benchmarks and release validation |
| `docs/` | Quick starts, recipes, API and protocol guides, behavior tables, supported platforms and migration decisions |

### Execution graph

```mermaid
flowchart TD
    A[App or repository] --> B[Scoped client]
    B --> C[Query coordinator]
    B --> D[Mutation coordinator]
    B --> E[Live session]
    C --> F[Request scheduler]
    D --> G[Durable outbox]
    G --> F
    F --> H[Remote adapter]
    H --> I[Version and scope checks]
    E --> I
    I --> J[Dataset owner]
    J --> K[Projection and delivery]
    K --> A
```

Ordinary online mutations may go straight through the scheduler. Cached reads can be served directly by the owner. All externally received values pass the same admission checks. Observer events are side effects of transitions and must never control correctness.

## 4. Ownership and consistency

### One owner per dataset and scope

| Mode | Canonical local representation | What observers receive |
|---|---|---|
| Query | Immutable response keyed by a request. Disk is a recoverable copy | Query snapshots for simple API responses, settings, charts |
| Entity | Versioned records by type and ID. Lists contain ordered IDs and paging metadata | Materialized projections with structural sharing |
| Database | Application tables and committed transactions. Other caches are derived | Bounded database queries plus independent refresh status |

Select one mode explicitly when registering a dataset. Two features may choose different modes. When a query returns normalized records, store membership in its query entry and canonical fields in the entity owner. Database-backed loads write transactionally and let the committed read emit. Do not emit the raw network response and then emit the same database read as a second authoritative result.

### Invariants every package must preserve

| ID | Invariant | Required mechanism |
|---|---|---|
| I1 | One session cannot read another session's data | Scope by client, environment, tenant, principal and permission partition. Advance a session generation on logout or permissions change |
| I2 | Late results cannot roll back accepted state | Check session generation, request generation and applicable revisions before committing in memory or on disk |
| I3 | A shared read has one execution per compatible identity | A single in-flight registry per client. Consumer cancellation removes its own interest |
| I4 | Refresh failure leaves usable data visible | Separate value, age, activity and failure. Enforce hard expiry even during errors |
| I5 | Replaying an operation cannot duplicate a supported business effect | Stable operation IDs, transactional server receipts and explicit replay safety. Unknown outcomes require reconciliation |
| I6 | Data and checkpoint move together | Atomic commit of each incoming page and its next cursor. Persist local edits and their outbox entries together |
| I7 | Missing ordered changes never become a silent success | Detect gaps, mark degraded, resubscribe or replay, rebuild from snapshot if required |
| I8 | Work and retained data have bounds | Limits for entries, bytes, queues, subscriptions, windows and replay buffers. Report saturation |
| I9 | User intent survives eviction and failures | Keep unacknowledged operations and overlays separate from disposable caches |
| I10 | Closing a client leaves no work that can publish | Fence outstanding callbacks, stop timers and workers, detach owned listeners and settle waiters |

### Commit rules

All writes to the same owner run through a serialized reducer or transaction. Capture the session generation and per-key generation before starting async work. A force refresh supersedes older work only when explicitly requested. Invalidation increments the generation. Reject stale completions even when transport cancellation is unavailable. Fence asynchronous persistence writes too.

Compare server revisions only within the same resource and revision domain using its adapter. Treat ETags and opaque cursors as equality or resume tokens. Never order them lexically. If overlapping writes have no comparable revisions, remember the owner's change counter when a fetch starts. On intervening writes, discard the uncertain result and request reconciliation instead of overwriting. Keep pending local edits as overlays on the accepted base. Reapply outstanding overlays in order after every commit.

**Race fixture.** A snapshot starts at revision 10. A live update advances item A to 12. A delayed snapshot returns revision 11. A stays at 12. A newer revision 13 deletion must also survive a late revision 12 response. If a snapshot has no comparable revision, refresh via the owner's reconciliation path. Never use device arrival times as authoritative ordering.

## 5. Public Dart API

The following examples define target call shapes. They are illustrative until implemented. Turn them into compiled examples using fake providers and keep those examples in CI. Use distinct Dart method names for the two styles.

```dart
final client = DataClient(
  scope: DataScope(environment: 'demo', tenant: 'team7', principal: 'user4'),
  config: const ClientConfig(maxConcurrentReads: 6),
);

final articles = Query<List<Article>>(
  key: QueryKey(['articles', {'locale': 'en', 'sort': 'newest'}]),
  fetcher: (ctx) => api.articles(cancel: ctx.cancelToken),
  policy: const QueryPolicy(
    mode: ReadMode.staleWhileRevalidate,
    staleTime: Duration(minutes: 2),
    retentionTime: Duration(minutes: 15),
    maxAge: Duration(hours: 2),
  ),
  tags: const {'articles'},
);

final subscription = client.watch(articles).listen(renderArticles);
final current = await client.fetch(articles);
final profile = await client.fetchOnce<Profile>(
  key: QueryKey(['profile', 'me']),
  fetcher: (ctx) => api.me(cancel: ctx.cancelToken),
);
await client.refresh(articles);
await subscription.cancel();
await client.close();
```

### Extension interfaces

Keep the first implementation small. Introduce a contract with its first real consumer. Define these public behaviors before adding any optional connector.

| Interface | Operations and ownership |
|---|---|
| `Clock` and `TimerScheduler` | UTC now, elapsed duration and cancellable scheduled callback. Fake time advances both deterministically or changes wall time independently |
| `ReadHandle<T>` | A cancellable one-shot read via `client.start(query)` exposes `result` and idempotent `cancel()`. Plain `fetch` is the convenience path for callers awaiting the whole operation |
| `DataPlugin` | Install once per client, declare capabilities, return a disposable registration. Duplicate exclusive owners fail before work begins |
| `OwnerAdapter` | Read a projection, observe distinct projections, accept a guarded change set and report a commit revision. A failed write emits no committed revision |
| `RealtimeSource` | Open a scoped topic, emit decoded envelopes and health transitions, optionally resume, close owned resources |
| `SyncAdapter` | Declare capabilities, fetch snapshot pages, pull changes, submit operations and optionally look up receipts. Return typed unsupported results for missing features |
| `DataObserver` | Receive redacted events without awaiting observer work on the data path. Detachment releases retained references |

Initialize client dependencies before accepting operations that require them. If an optional adapter fails to initialize, fail the dependent capability explicitly. Keep independent memory-only resources available. Dispose in reverse order of successful registration. Close externally supplied clients and stores only if ownership was explicitly transferred.

### Client operations

| API | Behavior |
|---|---|
| `fetch<T>(Query<T>)` | Return a future of the first acceptable value under policy or a typed failure. Background completion is visible through watch and observers |
| `fetchOnce<T>(key, fetcher, …)` | Construct the same query internally. No independent execution path |
| `watch<T>(Query<T>)` | Lazy, multi-consumer stream. Each new listener receives the current eligible snapshot, then distinct transitions. Last detach starts retention |
| `peek<T>(query)` | Synchronous memory-only snapshot, no I/O. Respect scope and hard expiry |
| `refresh<T>(query, supersede: false)` | Await a network validation or fresh value, join a compatible refresh by default. Fail explicitly if refresh fails |
| `prefetch<T>(query)` | Low-priority cancellable warmup with completion outcome. Promote the same job if a foreground reader joins |
| `invalidate(key, exact: true)` | Mark stale and fence earlier writes. Refetch active queries once. Allow structural prefixes and scoped tag invalidation |
| `evict(key)` | Drop disposable copies, preserve pending writes. Active listeners get a consistent transition |
| `mutate(definition, input)` | Return an operation handle with ID, progress and eventual typed outcome. Durable operations can be reattached after restart |
| `close()` | Idempotent async shutdown. Cancel owned work, settle outstanding consumers and release owned adapters. Reject new calls after closure |

`QueryContext` supplies cancellation, deadline, attempt number, operation correlation ID and optional validators. Keep tokens and credentials in the application's provider. Support simple `Future<T>` functions and an advanced result type for `value`, `notModified` and cache metadata. A plain future may be impossible to cancel at transport level. Always suppress invalid late commits.

### Identity and state

- Make `QueryKey` an immutable, deeply copied structural value. Include endpoint namespace, version, filters, locale, sort, selected fields and page parameters affecting the result. Sort map keys recursively, preserve list order and type distinctions. Reject mutable objects, non-finite numbers, ambiguous dates and unsupported keys. Use explicit stable encoding for persistent identity and compare canonical keys even if hashes match.
- Scope automatically. A token, password or raw authorization header must never be part of a key. Encode platform-sensitive large identifiers as strings. Never use Dart's process-local hash code as a disk ID.
- Associate a key with one declared result schema, owner and compatible resource definition. On conflicts fail with an actionable configuration error. Do not use closure identity for equality. Keep per-listener display choices separate from shared transport policy.
- Represent values as `Absent<T>` or `Present<T>`, including a successful nullable value. A snapshot contains value, source, last validation time, freshness, fetch status, optional failure, pending-write count and local revision. The stream carries expected operational failures as states so watching can recover.
- Derive loading from absent value plus active work, refreshing from present value plus active work and stale from policy or invalidation. Keep offline, expired, paused, refreshing and pending writes distinguishable. A successful empty list is data.

| Failure family | Required behavior |
|---|---|
| `offline`, `timeout`, `transport`, `rateLimited` | Include retry eligibility, next delay and safe context. Preserve an eligible previous value |
| `unauthenticated`, `forbidden` | Pause affected work, call the app's recovery hook once per scope and clear inaccessible projections |
| `conflict`, `uncertainOutcome`, `cursorExpired` | Route to conflict, reconciliation or complete snapshot recovery |
| `decode`, `validation`, `configuration` | Fail deterministically with a safe cause. Never cache a malformed success |
| `storage`, `capacity` | Distinguish recoverable cache loss from an uncommitted durable operation |
| `cancelled`, `closed` | Settle the affected consumer without poisoning shared cached data |

## 6. Query execution

### Resolution order

1. Resolve effective defaults from client, dataset and operation. Validate durations, definition and scope. Skip cache work when the policy requires it.
2. Inspect memory synchronously. On a miss, coalesce disk hydration. Decode and validate identity, schema and age. A disk completion cannot overwrite a newer remote or live commit.
3. Deliver eligible cached data immediately. For missing or stale values, apply the read policy. Register or join a shared operation **before** starting asynchronous transport work.
4. Schedule with bounded concurrency. Decode once. Validate the response and admit it through the owner's commit rules. For ordinary cache writes, a disk failure may leave a usable memory result with a diagnostic. Durable changes require a successful transaction before success.
5. Publish only distinct snapshots. Remove only the matching generation from the registry on completion. On retry or failure retain prior eligible data. Handle abandoned background errors without unhandled futures.

| Mode | Eligible cached value | Miss or expired | Remote completion |
|---|---|---|---|
| `cacheOnly` | Return fresh or stale | Typed cache miss | No network |
| `cacheFirst` | Return fresh. Revalidate stale before returning | Fetch | Stale fallback only when explicitly enabled and still eligible |
| `networkFirst` | Attempt remote first | Fetch | Fall back to eligible cache on allowed transient errors |
| `networkOnly` | Bypass cached read | Fetch | Update the owner on success |
| `staleWhileRevalidate` | Return now, revalidate only if stale | Fetch | Watchers receive the new snapshot or refresh error |
| `cacheAndNetwork` | Return now, always refresh | Fetch | Watchers receive completion |
| `noStore` | Bypass reusable state and persistence | Fetch privately | Return directly. No query retention, shared cache update or payload logging |

`noStore` is a one-shot mode. Reject it for persistence, warmups and shared watches. Restrictive server caching directives must be honored where the adapter exposes them. A conditional HTTP 304 validates a corresponding existing body. If no body exists retry once unconditionally. Surface a repeated bodyless response as a protocol error.

### Initial tuning values

These are proposed, configurable engineering defaults. Benchmark them before stabilization. A dataset may require stricter policies.

| Control | Starting value | Rule |
|---|---|---|
| Read policy | Stale-while-revalidate | Start with memory only. Disk requires a codec and explicit opt-in |
| Freshness | 30 seconds | Fresh while age is less than stale time. Invalidation makes it stale immediately |
| Inactive memory retention | 5 minutes | Start when last observer leaves or a one-shot read finishes |
| Hard maximum age | 24 hours | Never serve a value at or beyond this age. No implicit offline override |
| Memory | 256 inactive queries, 16 MiB estimated total | LRU first. Include registered size estimates. Reject oversized admissions and signal pressure when active values dominate |
| Scheduler | 6 reads total, 4 per host, 2 background | Smallest applicable limit wins. Reserve capacity for foreground work |
| Waiting queue | 256 jobs | Drop speculative prefetch first, then reject with a typed capacity outcome |
| Read recovery | Up to 3 total attempts, 30-second total deadline | Full jitter with 250 ms base and 5-second cap, bounded by total deadline |
| Polling and predictive fetch | Disabled | Opt in by visibility, cost and dataset. One poll at a time |

Use monotonic elapsed time for live scheduling. Persist UTC validation time for restoration. Treat suspicious wall-clock rollback as requiring validation. A timer is not proof of freshness. Check age at delivery and re-evaluate visible values at expiry. Memory eviction must never delete a canonical database row, pending mutation or checkpoint.

### Scheduler and lifecycle

- Rank critical user actions, visible reads, normal reads, prefetch and background refresh. Age waiting jobs upward so low-priority work progresses. Provide per-host and global limits, bounded mutation lanes and explicit per-entity serialization. Never deduplicate writes by matching payloads.
- Each consumer owns a detachable wait handle. Cancel transport only when all interests disappear and no warmup policy keeps it alive. A provider ignoring cancellation may still be running. Track it until settled or fenced and released under a bounded timeout policy.
- Respect request deadlines and server `Retry-After`. Retry eligible read failures such as temporary network errors, 408, 429 and selected 5xx responses. Do not loop on validation, decoding or permission failures. Retry writes only under the replay contract in section 9.
- Treat connectivity signals as hints. On app resume or reconnect, merge duplicate triggers, revalidate stale active queries with jitter, resume eligible operations and avoid waking the entire disk cache. Pause invisible polling, cancel obsolete searches and expose debouncing as a separate opt-in.
- Batch only when an adapter declares a compatible endpoint, scope and per-item response mapping. Bound batch latency and size. Return partial failures by key. A failed item cannot invalidate successful siblings.
- Support independent parallel reads and dependent queries whose inputs become available after a parent succeeds. Detect dependency cycles. Child identity includes the relevant parent values. Cancel or fence children when those values change.

## 7. Entities and large datasets

### Normalized records

Register an entity codec with stable ID extraction, field-presence semantics, optional version comparison and merge strategy. Provide `upsert`, `upsertAll`, `patch`, `remove`, `watchById`, `select` and atomic `transaction`. Distinguish a missing field from an explicit null. Reject patches against an unknown base unless the adapter provides a complete replacement.

Track record and index dependencies. Store ordered IDs for list membership, with immutable records referenced by ID. Reuse unchanged subtrees and notify selectors only when projected values differ. Update secondary indexes and relation edges atomically. Batch writes publish one coherent change set. Invalidate or recompute affected list membership when an edited field changes a filter or sort. Never silently insert an entity into a server-ranked list whose position is unknown.

Keep deletion markers until safe compaction. Retain references from active queries, pending writes and pinned selections. Bound unreferenced entities using budgeted cleanup, including cyclic references. Use local indexed queries for full-dataset searches. A filtered memory window must be labelled as partial.

### Paged and windowed queries

```dart
final feed = InfiniteQuery<Article, String>(
  key: QueryKey(['feed', 'following', 'v1']),
  fetchPage: (ctx, cursor) => api.page(after: cursor, limit: 50),
  policy: const PagePolicy(maxPagesInMemory: 10, prefetchPages: 2),
);
```

A page contains ordered items, optional next and previous cursors, explicit boundaries and optional snapshot revision. Page keys include direction, resource identity and normalized filters. Cursors stay opaque. Offset adapters expose a stable secondary sort key and document possible gaps under concurrent edits.

| User action or event | Required behavior |
|---|---|
| Open list | Restore saved window around a stable anchor or fetch first page. Avoid materializing every record |
| Scroll to boundary | Deduplicate identical page requests. Prefetch one or two pages if allowed. Cancel obsolete prefetch on rapid reversal |
| Page overlaps | Deduplicate by identity, keep stable order and newest accepted record. Stop on repeated cursor or no forward progress |
| Change search or filter | Reset pagination generation. Late pages cannot enter the new list. Allow a previous result only with clear transitional metadata |
| Page fails | Preserve loaded pages. Retry that page without resetting the entire list |
| Evict or prepend | Preserve visible item ID and offset. Keep cursor breadcrumbs or a seek strategy for reverse navigation |
| New item shifts ranking | Preserve the viewport. Expose a pending-new-items signal or explicitly re-anchor on refresh |

For million-row workloads, use indexed range queries and keyset pagination where supported. Project only visible columns. Chunk imports, exports, sorting and aggregation, report progress and support cancellation between chunks. For live counters and charts, apply incremental changes to affected buckets and periodically verify against a full reference computation.

**Adaptive features.** Begin with deterministic LRU, explicit prefetch and fixed concurrency. Later add frequency-aware admission, size and priority weighting, shrinking windows under pressure and bounded per-host concurrency based on observed latency and throttling. Accept explicit navigation and scroll hints for predictive fetch. Keep prediction local, avoid sensitive identifiers, honor metered network preferences, cap wasted bytes and allow each feature to be disabled. Ship an adaptive policy only if replayed workloads improve a declared metric without violating correctness or memory limits.

## 8. Real-time processing

A connection transports events. A topic session owns ordering and recovery. A reducer updates the dataset. A delivery policy controls how often consumers see derived state. Keep these four responsibilities independent.

### Subscription contract

A source declares a topic key, authentication scope, connection factory, decoder, supported replay strategy and channel limits. It exposes data, health transitions, recoverable errors and asynchronous close. Provide adapters for ordinary Dart streams, WebSocket, SSE and scheduled polling. Allow Firebase, Supabase and GraphQL sources through the same contract without hard dependencies.

Multiplex only compatible endpoint, credential and protocol scopes. Share each topic using reference counts. Release topics after the last subscriber and a configurable grace period. Refresh credentials through the host application. Use heartbeat and idle timeout only when supported. Reconnect with capped jitter, resubscribe once per topic and fence callbacks from old connections.

| Processing contract | Example | Allowed optimization |
|---|---|---|
| Latest absolute value per ID | Quote, location | Retain newest comparable value per key within a bounded interval |
| Ordered delta | Order book, cumulative quantity | Validate and apply every required change. Batch publication |
| Independent event | Audit entry, message | Persist or process each unique ID and preserve required order |
| Merge patch | Partial profile fields | Merge according to field presence and revision semantics |
| Accumulate | Counters and chart buckets | Combine proven associative inputs. Deduplicate before accumulating |
| Sample presentation | Sensor graph | Sample a derived view while preserving underlying required events |

### Gap-safe snapshot and delta sequence

```mermaid
sequenceDiagram
    participant C as Topic session
    participant W as Live source
    participant A as Snapshot API
    participant S as Dataset owner
    C->>W: Subscribe and start bounded buffer
    C->>A: Fetch versioned snapshot
    W-->>C: Buffered event ranges
    A-->>C: Snapshot through revision N
    C->>C: Drop covered ranges and validate bridge
    alt Contiguous coverage
        C->>S: Install snapshot and replay required changes
        C->>S: Apply subsequent validated changes
    else Gap or overflow
        C->>S: Mark data degraded
        C->>C: Restart recovery with bounded backoff
    end
```

For an adapter with contiguous inclusive ranges `[first,last]` and last applied revision `r`, ignore ranges ending at or before `r`. Require coverage of `r + 1`. An event starting after that point indicates a gap. Overlapping ranges are safe only if the adapter can trim covered operations or supplies idempotent absolute replacements. Otherwise recover a fresh snapshot. Other providers must define their own continuity test. Never invent sequence numbers from timestamps.

Build the replacement in staging and expose it atomically after catch-up. Keep the old view visibly stale until continuity is restored. Cap retry loops. If replay and snapshots are unavailable, expose degraded status and use an application-provided reconciliation fetch. Do not label an unverifiable stream gap-free.

**Worked fixture.** Begin buffering events 100, 101 and 102 while a snapshot returns through 100. Drop 100, apply 101 and 102 once. Receive 104. Do not apply it across the missing 103. Replay from 102 or stage a new snapshot. If a late original socket emits 103 after reconnection, ignore its retired generation.

### Pressure and publication

Start the synthetic market example with a 100 ms publication interval and configurable caps of 4,096 events or 4 MiB per topic, whichever comes first. Also enforce a global buffer budget. Treat those as test settings. Measure queue lag and bytes, incoming, processed, coalesced and published counts. Apply upstream flow control where available. On overflow discard replaceable intermediate values only under the declared policy. For ordered data, pause or resynchronize. For durable events, persist to bounded storage or stop intake with an explicit failure. A paused consumer cannot accumulate an unbounded stream queue.

Use separate sinks for lossless processing and sampled UI projections. Publish only changed IDs or affected chart buckets. An inactive screen may suspend delivery while a required background subscription continues. On resume emit the latest coherent view. Never debounce incoming business events as a shortcut to smooth rendering.

## 9. Mutations and offline sync

### Three write modes

| Mode | Behavior | Supported even without a sync SDK |
|---|---|---|
| Online only | Validate on server, then accept result and invalidate dependent queries | Yes |
| Optimistic online | Layer a provisional update while the call is active. Confirm or rebase on completion | Yes, with explicit uncertain-outcome handling |
| Durable offline | Commit intent and local view atomically. Replay with capability checks and recover after restart | Requires a transactional local store. Safe automatic replay also needs server support |

Define serializable operation types with versioned codecs and registered handlers. Persist data and handler IDs, never Dart closures, access tokens or live object references. The API exposes pending, confirmed, rejected and uncertain outcomes separately. A locally saved edit must not appear server-confirmed.

### Minimal durable state

| Logical store | Identity and required fields |
|---|---|
| `records` | Scope, collection, entity ID, accepted payload, remote revision, tombstone and local revision |
| `outbox` | Scope, immutable operation ID, handler and schema version, target, base version, payload, dependency IDs, sequence, state, attempts, next retry, lease, creation time and safe failure code |
| `overlays` | Target and operation ID, local order and reversible patch or deterministic recompute input. May be derived from the outbox |
| `checkpoints` | Scope, collection or partition, protocol and filter version, opaque cursor and snapshot epoch |
| `id_map` | Temporary client ID to server ID mappings for dependent operations when the server assigns IDs |
| `conflicts` | Target, base if available, intended local value, current remote value or deletion, reason and resolution state |

Use uniqueness constraints on scoped operation IDs and entity identities. Index eligible outbox work by scope, status, next retry and sequence. Ensure concurrent writers cannot claim the same lease. A durable adapter must execute changes across these records in one transaction or provide equivalent crash-safe guarantees. A simple key-value cache cannot advertise this capability.

### Write and recovery algorithm

1. Validate input and permissions available locally. Produce an operation ID once. In one transaction, append the operation, store dependencies and create its local overlay. Only after commit publish a pending result. Reject offline writes visibly if storage is full.
2. Schedule eligible work in dependency order. Serialize conflicting changes to the same entity. Allow bounded concurrency across independent targets. Detect cycles and block dependents when their prerequisite is rejected.
3. Claim work using a lease and fencing token. Send the original ID and stable body with the base revision. The server owns final authorization. Limit retry attempts and pause the queue on an invalid session.
4. On acknowledgment, atomically commit the accepted base if newer, persist ID mappings, clear the acknowledged overlay, rebase later edits and release dependencies. Handle a remote echo arriving before the acknowledgment without double-applying it.
5. On permanent rejection, remove or flag only that operation's provisional effect. Recompute the visible value from the base plus remaining valid intent. Keep a recoverable failure record with retry, edit or discard actions.
6. On a lost response after dispatch, reuse the same ID only if the server guarantees replay safety within its retention window. Otherwise mark the effect uncertain and ask the adapter to reconcile. Never create a new operation ID merely to retry an unknown outcome.
7. On restart, recover expired leases, reload pending changes and resume only in the correct authenticated scope. Persist retry times. Distinguish operations known never to have been sent from possibly delivered ones. Old workers cannot commit against new leases.

```mermaid
stateDiagram-v2
    [*] --> Pending
    Pending --> Sending
    Sending --> Confirmed
    Sending --> RetryWait
    RetryWait --> Pending
    Sending --> Conflict
    Sending --> Uncertain
    Sending --> Rejected
    Uncertain --> Confirmed
    Uncertain --> Pending: Safe replay established
    Conflict --> Pending: Resolved successor
    Conflict --> Discarded
    Rejected --> Discarded
    Confirmed --> [*]
```

Logical state diagram only. A resolved conflict that changes the payload creates a new operation linked to its predecessor. Never reuse an idempotency key with different content. A queued edit may be cancelled if unsent. A confirmed effect needs an explicit compensating business operation.

### Pull and conflict rules

- Serialize synchronization per partition. A normal cycle authenticates, negotiates capabilities, pulls through a known high-water mark, rebases outstanding intent, pushes eligible changes and pulls echoes until caught up or a work budget is exhausted. Resume later from the last committed cursor.
- Apply updates, deletes and the returned cursor atomically per page. On crash, retry from the previous committed cursor. Reject non-progressing pages and inconsistent epochs. A snapshot rebuild uses staging tables and preserves outbox entries, unresolved conflicts and mappings.
- Support server wins, authorized client retry against the latest base, trusted server last-write ordering, three-way field merge, custom deterministic resolution and manual review. Default to explicit conflict when intent cannot be proven safe. If the base is unavailable, do not infer a safe three-way merge. Handle update-versus-delete explicitly.
- Example with two pending edits. A changes a title, B adds a label. A is rejected after B is visible. Rebuild from the accepted base with B's label. Never roll back the entire record to the value before A.
- A login change freezes old-scope operations. Offer retention under the original protected scope, explicit export where appropriate or confirmed discard. Never send them as another user.

## 10. Optional sync protocol

**Delivery order** — Existing APIs first, then custom sync adapters, then a documented open protocol with conformance fixtures, then Node.js/TypeScript and Dart implementations. No hosted service is required. This section is the draft v1 contract to validate before freezing.

### Capabilities

| Capability | Required server behavior | If missing |
|---|---|---|
| Standard reads | Return complete resources or documented pages | App provides a custom fetcher |
| Incremental pull | Stable scope-bound cursor and deletion history | Revalidate or replace a complete snapshot. Never infer deletes from a partial page |
| Conditional writes | Atomic base-version comparison or equivalent | Reject unsafe overwrites or use explicit app rules |
| Safe retry | Stable operation receipts and documented lifetime | Reconcile ambiguities before resend |
| Live recovery | Replay token or consistent snapshot with change boundary | Mark uncertain freshness and refetch |
| Notification | Authorized hints that data may have changed | Poll or refresh on demand |

Negotiate protocol major version, collection schema, maximum page size, maximum operation count and bytes, supported conflict modes, receipt retention and replay capabilities. Unknown optional fields may be ignored. Reject incompatible major versions and unknown mandatory operation types. Use JSON over HTTPS for the reference API. Encode opaque IDs, revisions and cursors as strings. Bind all requests to server-derived access scope. No secrets in URLs.

| Endpoint | Contract |
|---|---|
| `GET /sync/v1/capabilities` | Return supported features and bounds |
| `GET /sync/v1/snapshot` | Produce a consistent paged snapshot identified by a token and a corresponding catch-up cursor |
| `GET /sync/v1/pull` | Accept collection, optional cursor, filter identifier and limit. Return ordered changes and next cursor with `hasMore` |
| `POST /sync/v1/push` | Accept a bounded list of operations. Return one correlated result for every operation, including partial failures |
| `GET /sync/v1/subscribe` | Optional SSE hints for an authorized collection. WebSocket may implement the same hints. Pull remains authoritative |
| `POST /sync/v1/receipts` | Optional scoped lookup of uncertain operation IDs. Unknown or expired receipt alone does not prove non-delivery |

### Portable examples

A successful pull for a task collection returns the following page.

```json
{
  "collection": "tasks",
  "epoch": "e3",
  "changes": [
    {"kind":"upsert","id":"101","revision":"5","value":{"title":"Review draft"}},
    {"kind":"delete","id":"102","revision":"3"}
  ],
  "nextCursor": "c-105",
  "hasMore": false
}
```

A device submits an edit based on the previous version.

```json
{
  "operations": [
    {
      "operationId":"op-901",
      "collection":"tasks",
      "id":"101",
      "kind":"patch",
      "baseRevision":"4",
      "patch":{"title":"Review final draft"}
    }
  ]
}
```

A valid response can carry a conflict without failing unrelated operations.

```json
{
  "results": [
    {
      "operationId":"op-901",
      "status":"conflict",
      "current":{"id":"101","revision":"5","value":{"title":"Review draft"}}
    }
  ]
}
```

- For `applied` return operation ID, canonical entity ID, revision and accepted record or tombstone. A replay returns the stored result, including the same ID mapping. For `rejected` include a stable safe code. For `retryable` include an optional delay and declare whether the operation was applied. Unknown outcomes follow section 9.
- Use `create` with a client ID or returned mapping, `patch` with explicit fields and `delete` with a base revision. Define field removal separately from null. Freeze schemas, field-size bounds, error codes, authentication behavior and test vectors in `protocol/v1/` before SDK implementation.
- Use 400 for malformed envelopes, 401 for missing authentication, 403 for denied scope, 409 for idempotency-key misuse, 410 for an expired cursor, 413 for oversized inputs and 429 for throttling. A 410 triggers consistent snapshot recovery. Avoid exposing records a caller can no longer see.
- Pin a high-water mark while paging. A mutation committed during snapshot creation must appear in the snapshot or subsequent catch-up. Use commit-ordered change tracking or an equivalent mechanism proven safe against transactions completing out of allocation order. Advance the cursor only over changes safe to acknowledge.
- Authorize every collection, entity and permitted field. When membership changes, issue removal events or invalidate the partition epoch and rebuild. Recheck access before replaying stored receipts. Keep change history and tombstones long enough for the declared sync window, then expire old cursors explicitly.
- Atomically associate principal, operation ID and canonical payload identity with a result alongside the mutation and change log. Concurrent duplicate submits produce one effect. If a business effect crosses a transaction boundary, require downstream idempotency or a transactional outbox and reconciliation. Publish the real limits of these guarantees.

### Reference SDK deliverables

Build the protocol fixtures and a local reference service first. Provide a Node.js/TypeScript SDK, then a Dart server SDK with matching fixtures. Each exposes middleware or handlers, authenticated-scope injection, collection allowlists, schema validation, database transaction hooks, change tracking and receipt storage. The application's business service must explicitly map permitted actions. No automatic exposure of database tables. Use PostgreSQL as the first proposed durable reference adapter and a deterministic in-memory version solely for tests.

Run the same Dart client against both services, including duplicate submissions after server restart, mixed results, cursor expiry, permissions revocation, pagination during concurrent commits and reconnect storms. Include a guide for implementing another language using only the published specification and fixtures.

## 11. Flutter and execution platforms

### Flutter integration

- Provide `DataClientScope` with explicit ownership, `QueryBuilder<T>`, a typed selector, a paged controller and an optional entity integration. Preserve previous eligible values during refresh and expose a separate failure/retry state. Include skeleton, successful empty, offline, stale, refreshing, exhausted and partially failed examples.
- Bind a subscription on initialization, rebind when client, key or selected projection changes, and cancel on disposal. Do not start requests during every build. A new consumer of an active query receives its current snapshot. Prevent emissions to disposed consumers.
- In BLoC, let the repository map snapshots to domain-friendly data and freshness. A use case exposes a stream. The BLoC owns its subscription and UI intent. Keep the domain free of package types. Show a Riverpod recipe and a direct Flutter recipe against the same repository. Provide a GetIt composition example without requiring GetIt in any core library.
- Use lazy lists, stable entity keys and per-row subscriptions or selectors. An unchanged row need not rebuild for another item's price update. Split list membership, item content and header refresh indicators. Pin an anchor during rapid re-ranking. Recalculate visible ordering at a configurable cadence.
- Frame-aware publication batches dirty presentation projections at most once per frame or the configured slower interval. Keep reduction and persistence independent of UI scheduling. Suspend animation and speculative work offscreen. On foreground, deliver the most recent verified snapshot and coalesce refresh triggers.
- Use scroll velocity, direction and distance to the boundary as optional hints. Revoke obsolete prefetch without cancelling work needed by another screen. Subscribe to active and near-visible high-cost topics only when the dataset's correctness contract permits.

### Worker execution

Expose an executor with inline, native one-off isolate, reusable worker pool and adaptive policies. Begin with inline asynchronous I/O. Offload expensive decoding, indexing, diffing and aggregation only after measuring end-to-end latency, transfer bytes and UI frame cost. Workers receive transferable inputs or registered messages and return immutable results tagged with the originating generation. Keep owner commits serialized. No database handles, sockets, UI objects or credentials in transferred jobs.

| Target | Execution and test plan |
|---|---|
| Standalone Dart VM | Test without Flutter imports. Include CLI shutdown, long-lived server clients and request-scoped isolation |
| Android and iOS | Real device profile-mode scrolling and reconnect tests. Exercise pause, resume, memory pressure, process death and restart |
| Windows, macOS, Linux | Compile and run native examples and persistence migrations per OS. Validate shutdown, file locking and lifecycle hooks |
| Dart web and Flutter web | Conditional adapters, bounded cooperative chunks and optional browser workers with explicit message contracts. Test browser storage limits, page reload and multiple tabs |

Each isolate or browser tab has its own in-flight registry by default. Never promise cross-tab deduplication without a coordinator. For a shared durable store, require exclusive ownership or transactional leases and session fencing across processes. Test a suspended tab returning after another tab has taken ownership.

**Proposed release matrix.** Aim for portable Dart core from the start, with VM and browser tests continuously. Gate the first mobile release on Android, iOS and standalone Dart VM. Publish web and desktop support for each adapter as it passes its own gates. Record untested targets as experimental or unsupported. Flutter web `compute` alone does not move CPU work off the main thread. Verify runtime behavior for the pinned toolchain.

## 12. Storage and isolation

### Separate storage capabilities

| Contract | Minimum interface | Data loss policy |
|---|---|---|
| `CacheStore` | Read, batch put, remove, enumerate by scope and tag, prune, clear scope, close | Disposable. Evict corrupted or incompatible entries and fetch again |
| `RecordOwner` | Read, watch projection, apply validated change set, transact | Honor dataset ownership. Never discard application tables on cache cleanup |
| `DurableSyncStore` | Transaction, lease, enqueue, pending state, checkpoints, ID mapping, conflict resolution and migrations | Preserve recoverable intent. Stop and report if a safe migration is unavailable |
| `Codec<T>` | Stable schema ID, version, encode, decode and optional migration | Schema mismatch cannot fall through to an unchecked cast |

Drift is the first official adapter. Support an SDK-managed database for disposable query persistence and an app-supplied database for integrated operation. Clearly declare who closes the connection. Use the same transactional database for related writes and checkpoints, or implement a verified recovery journal. Two independent database transactions do not provide atomicity. Keep indexes on scoped key, expiry, tags, reference IDs and ready operations. Batch writes without delaying durability promises.

A persisted cache entry stores scope, canonical key and schema version, encoded value, validators, revision, validation time and expiry metadata. Coordinate tombstones and generation fences so a late disk write cannot undo an eviction. Cache hydration is lazy and budgeted. Deduplicate simultaneous restores. Re-read only the active window after memory pressure.

Drift table changes may rerun unrelated watched projections. Use limited, indexed queries, distinct projection equality and change sets. Avoid a full watched table per visible row and a query per element after each frame. External writes must notify the adapter or trigger controlled reconciliation.

### Privacy and recovery checklist

- Private data uses explicit per-principal and per-tenant scopes, including environment and access partitions. Server processes must never share private request caches by accident. Public sharing must be explicit.
- Keep credentials in the application's authentication provider. Use authenticated, protected transport in production. Validate remote content, limit payloads and redact exceptions. Applications choose protected storage and key management as appropriate. Do not imply ordinary persistence supplies encryption.
- On logout, immediately fence old generations, stop subscriptions, detach readers, cancel eligible work and clear private disposable copies. Retained pending intent must remain inaccessible to other accounts. Provide a documented purge path with explicit treatment of unsent operations.
- Test schema upgrades from every supported prior durable schema. For unrecognized durable versions fail safely without dropping tables. Simulate locked disk, quota exhaustion, malformed cache bytes, interrupted migrations and device clock changes. Never silently downgrade a required durable write to memory.
- Disable network telemetry by default. Exclude secrets, raw keys, query text, payloads, tokens, account IDs, private URLs and stack traces containing sensitive values from diagnostic events. Production diagnostics require explicit opt-in, bounded retention, sampling and an off switch.

## 13. Observability

### Event contract

A small core observer accepts immutable, redacted events. Include monotonic timestamp, ephemeral trace and parent IDs, approved operation label, source, outcome, elapsed time, attempt, counters and safe reason codes. Use low-cardinality labels. Guard observer exceptions, bound buffers and count dropped diagnostic events. Slow observers must never hold an owner transaction open. An observer can be removed without restarting the client.

| Panel | Questions to answer |
|---|---|
| Queries and cache | Is the result fresh, stale, inactive or expired? Was it served from memory, disk or network? What caused eviction? |
| Requests | Was the job queued, joined, throttled, cancelled or retried? How long did each stage take? |
| Entities and pagination | How many IDs changed? Which projections emitted? How many pages and bytes are retained? |
| Real-time | What is the gap count, queue high-water mark, processing lag and publication rate? |
| Sync | How many operations are pending, blocked, uncertain or conflicted? How old is the oldest one? |
| Timeline | Which operation connected the initial cache lookup, remote validation, database commit and first visible result? |

Measure successful cache serves per eligible logical read, shared joiners per compatible network demand, actual remote calls, time to first usable result, time to confirmed freshness and frame distributions separately. Count partial or failed outcomes. Report avoided bytes only when a declared comparable baseline exists. Label estimates.

### TraceLens and DevTools

The existing package name is `tracelens`. Verify its published version, supported platforms and documented public hooks immediately before implementing the bridge. Use an optional package or app-wired observer. If no public bridge is possible, document side-by-side use, keep core instrumentation functional and record the precise missing hook. Do not access private APIs or assume the initial release supports custom events.

Build a read-only Flutter DevTools extension after stabilizing event contracts. Use an opt-in development transport and a bounded ring buffer. Include start/stop, clear, filter, drill-down by ephemeral trace ID and redacted export. Test that production builds have no exposed debug endpoint. The standalone CLI must have a local text or JSON diagnostic sink without requiring Flutter.

## 14. Verification

### Test pyramid and reproducibility

Use unit and model-based tests for reducers, policies and scheduling. Run a shared behavior suite against each storage or transport adapter. Integrate real Drift files, a loopback server and deterministic live streams. Test Flutter widgets and lifecycle in integration builds. Run the optional protocol fixtures against both reference SDKs. Keep all fixtures synthetic and runnable without exchange credentials, third-party data feeds or a hosted service.

For seeded interleaving tests, compare the optimized store with a simple serial reference model. Randomly interleave fetch, hydrate, invalidate, detach, reconnect, mutate, acknowledge, delete and logout. Persist the seed and minimal failing event sequence. Include invariant IDs in tests and failure reports.

| Case | Action | Passing evidence |
|---|---|---|
| T01 · I3 | Start 1,000 identical cold reads before resolving the provider | Exactly one provider execution in that client, 1,000 correct completions |
| T02 · I3, I10 | Cancel one of two waits, then both in a separate run | First run completes the remaining reader. Second requests cancellation once. No orphan listeners |
| T03 · I4 | Advance time just before, at and after both freshness boundaries. Fail refresh | Cached value survives allowed failure. Hard-expired value never appears as usable |
| T04 · I1, I2 | Change account during a request and a deferred disk write | No previous result or operation enters the new scope. No purged data resurrects |
| T05 · I2 | Race an old HTTP result against a live update, patch and delete | Newer revision or tombstone wins. Unversioned ambiguity triggers reconciliation |
| T06 · I8 | Saturate queues, submit interactive work and promote prefetch | Configured concurrency and queue bounds hold. Critical work advances and background jobs eventually progress |
| T07 · I2, I8 | Page forward and backward, overlap IDs, reverse scroll, repeat cursor and change filters | Unique stable rows, bounded pages, retained anchor, no infinite fetch or obsolete page |
| T08 · I7 | Duplicate, reorder and omit ranges while snapshot loads | Matches reference once recovered. No false healthy state during gaps |
| T09 · I7, I8 | Overrun replaceable and ordered streams independently | Latest-value stream coalesces. Ordered stream pauses or recovers. Buffer stays bounded |
| T10 · I6, I9 | Force termination before and after committing an offline edit and an incoming page | Neither half-written intent nor cursor ahead of persisted records |
| T11 · I5 | Server commits, then disconnects before reply. Restart and resend | One business effect with receipts. Unsupported replay enters uncertain state |
| T12 · I2, I9 | Reject optimistic A after optimistic B. Deliver own echo early | B survives. A never applies twice. Dependencies rebase correctly |
| T13 · I6, I9 | Expire cursor with pending edits. Crash mid-snapshot | Rebuilt base converges and pending local intent remains recoverable |
| T14 · I1, I10 | Pause old worker, reclaim its lease and change permissions | Retired worker cannot publish or mutate protected state |
| T15 · I8, I10 | Open and close clients and screens repeatedly, including paused listeners | No increasing subscriptions, timers, connections or worker count after teardown |
| T16 · I1 | Put distinctive fake secrets in keys, headers, errors and bodies | No sentinel in events, DevTools, exports or logs. Observer failure does not alter results |
| T17 · I9 | Inject disk-full, corruption and migration failures | Failed durable saves are visible. Disposable cache recovers. Unsent records survive |
| T18 · I2, I8 | Sort nested key maps differently, vary an input, cache a nullable value | Equivalent keys join. Distinct keys remain separate. Present null is distinct from missing |

### Benchmark suite

The targets below are hypotheses and initial regression gates, never measured claims. Freeze a named reference device and browser, data distribution, seed, payload sizes, network settings, power conditions and toolchain before publishing comparisons. Use profile or release builds as appropriate. Separate cold start, warm memory, warm disk and offline runs.

| Scenario | Workload | First acceptance target |
|---|---|---|
| Shared read | 1,000 concurrent consumers on one key | 1 execution, 0 lost waiters |
| Large catalog | 1 million indexed synthetic rows, pages of 50, 10 resident pages | At most 500 page memberships after settling, excluding explicit pins. Verify indexed query plan |
| Warm access | Repeated lookups of 1 KiB entries on reference hardware | Proposed p95 under 5 ms memory and under 50 ms local disk, excluding UI frame wait |
| Live market | 1,000 events/s for 10 minutes, then burst to 10,000/s | Correct final state, 0 silent ordered loss, bounded backlog and recovery time reported |
| Entities | 100,000 IDs, seeded small patches, 20 visible rows | No full list rebuild per tick. Unchanged selected values cause zero data-driven row rebuilds |
| Offline replay | 10,000 pending edits across 100 partitions, duplicate retries and forced restarts | No lost accepted intent or duplicate supported effects. Report drain time and oldest pending age |
| Flutter scrolling | Continuous motion on a named 60 Hz device under active updates | Proposed fewer than 1% over-budget frames after warmup. Track UI and raster p95/p99. Use actual refresh interval for other devices |
| Soak | 2 hours of attach, detach, reconnect, expiry and memory pressure | Retained memory stabilizes within declared budgets and active resource counts return to baseline |

Report median, p95, p99 where sample size supports it, peak retained heap, CPU, GC activity, I/O bytes, dropped frames, queue peaks and recovery durations. Include setup and teardown costs separately. For repeatable microbenchmarks use warmup plus at least five measured runs and enough individual operations for percentiles. Compare against a direct provider, a naive full-refresh implementation and the last accepted build using identical fixtures.

Hard correctness failures always block the relevant release. For noisy timing regressions, rerun on controlled hardware. Investigate a confirmed increase above 10% in p95 or peak retained memory against the pinned baseline. Record rationale for any change in target. Never weaken a failing correctness test to reach a throughput number.

## 15. Milestones and release gates

Work in vertical slices. Each milestone includes tests, an example, measurements where relevant, docs and failure behavior. Release the basic client independently of optional components. Record partially verified cases in the ledger. Early phases run the portions of each test supported by that phase. Rerun the complete case when its last dependency lands.

| ID | Depends on | Build | Exit evidence |
|---|---|---|---|
| M0 | None | Workspace, analysis rules, SDK matrix, CLI example, test fixtures, CI and package-boundary checker | Clean checkout resolves. CLI runs without Flutter imports. Pure Dart smoke test works outside the Flutter workspace |
| M1 | M0 | Scope, typed keys, clock, cancellation, observer, memory cache, query registry, single-flight execution and stale-while-revalidate | First slice in section 1, T01–T03, T18 and the in-memory parts of T04–T05. CLI demonstrates cold load, warm hit and failed refresh |
| M2 | M1 | Complete read policies, scheduler, tags, polling, dependencies, retries, cancellation, conditional requests, basic mutation and Dio adapter | T06, deadlines, partial batches, dependency cycles, reconnect and each policy matrix test pass |
| M3 | M2 | Persistence codecs, Drift cache and app-owned database integration, migrations, cold restoration, Flutter client scope and builders | Restart while offline and show saved content. Database mode observes committed state. T04, T15 and cache and observer portions of T16–T17 on VM and mobile |
| M4 | M2, M3 | Pagination, windowing, normalized entities, selectors, indexes, optimistic overlays and large example | T05, T07, T12. Million-row and entity benchmarks reproduce. Verify selected row behavior on Flutter |
| M5 | M4 | Real-time engine, shared sessions, recovery, bounded buffers, worker execution and frame-aware delivery | T05, T08–T09, T12 and T15 with live events. Live market fixture recovers forced gaps during scrolling, with raw metrics |
| M6 | M3, M4 | Durable outbox, dependencies, conflict policies, custom pull/push adapter, lease recovery and offline example | T10–T14, T17. Two simulated devices converge or expose explicit conflicts. Verify crashes against a real database |
| M7 | M5, M6 | DevTools, opt-in TraceLens integration, adaptive policies and full release profiling | T16, benchmark reports and documented adapter compatibility. Unavailable TraceLens hooks block only the bridge |
| M8 | M6 | Freeze protocol draft after interoperability review. Build portable schemas, fixtures, local service and Node.js SDK | Dart client passes replay, expiry, permission and mixed-result fixtures against a durable server |
| M9 | M8 | Dart server SDK and common conformance runner. Publish implementation guide for other languages when authorized | Same wire fixtures and failure behavior pass against both services |
| M10 | Relevant earlier milestones | Cross-platform hardening, API audit, examples, release candidates and migration guidance per package | All applicable tests, supported-target evidence and release checks complete for each advertised feature |

### Progressive delivery

- **First useful developer preview after M2.** A CLI uses an ordinary async function. Demonstrate request sharing, retries, background refresh, cancellation, invalidation and an online mutation.
- **First general Flutter preview after M4.** Include a feed with search, paging, offline restart, a shared author entity and detail edits. Show BLoC and direct widget integration. A reviewer can run it with no backend.
- **Real-time and offline previews after M5 and M6.** Ship a synthetic market with injectable packet gaps, plus a two-device task editor with network, conflict and crash controls. Demonstrate a safe failure when the backend lacks receipts.
- **Stable releases by package.** Stabilize proven packages independently after the applicable M10 audit. Expose experimental features explicitly. Keep reference SDKs optional and separately versioned.

### Commands and CI

At setup verify current native workspace behavior on the installed stable toolchain. Use `flutter pub get` for the mixed workspace. Add `tool/check.dart` as a repository-owned orchestrator. The following are target commands to implement and document.

```sh
flutter pub get
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart run tool/check.dart --suite unit
dart run tool/check.dart --suite adapters
dart run tool/check.dart --suite flutter
dart run tool/check.dart --suite integration
dart run tool/check.dart --suite protocol
dart run tool/check.dart --suite benchmarks --seed 42
```

The runner invokes `dart test` inside pure Dart packages and `flutter test` in Flutter packages, with target-specific jobs for browsers, devices and servers. Use a standalone Dart consumer outside the workspace to detect accidental Flutter dependencies. CI checks format, public exports, analysis, generated-file consistency if applicable, unit tests and smoke examples for every change. Run heavy workloads, migrations, reconnect fuzzing and soak tests on scheduled or dedicated runners. A skipped platform must appear in the report. Never silently return success for an unavailable required suite.

## 16. Delivery checklist

### Per feature

- [ ] Define responsibility, inputs, output state, capability requirements, lifetime, error behavior and measurable bounds.
- [ ] Add positive, negative, cancellation, scope-change and recovery tests as applicable.
- [ ] Exercise a real public example, including refresh failure or degraded mode.
- [ ] Verify the layer introduces no forbidden dependencies, hidden shared data or secret-bearing diagnostics.
- [ ] Document defaults and how to override them. Update the ledger with evidence and remaining risks.

### Per published package

- [ ] Verify final package name, ownership, license, SDK constraints, dependency versions, public API surface and platform metadata.
- [ ] Include README, quick start, runnable example, changelog, API documentation, support matrix, migration guide, contribution and vulnerability reporting instructions.
- [ ] Exercise minimum and pinned stable SDKs, dependency downgrade and upgrade where supported, standalone install, and release artifact contents.
- [ ] Verify compatibility between packages, durable schemas and protocol versions. Additive optional protocol changes require compatibility tests. Breaking changes require a new major version and migration path.
- [ ] Run the appropriate pub publication dry run on a prepared candidate. Inspect included files for fixtures, private credentials and unrelated artifacts. Keep publication, external deployment and registry changes separate from implementation.
- [ ] Attach measured results and exact commands to the release review. Distinguish implemented, tested, experimental and planned capabilities.

### Acceptance demonstration

A reviewer should be able to start from a clean checkout and run these independently.

1. A Dart script requests one resource from many consumers, shows a shared request, then returns a warm result without network traffic.
2. A Flutter feed restarts offline, shows eligible cached articles, preserves scroll position during refresh and updates a shared author once across screens.
3. A synthetic market receives a burst, detects a missing event, exposes stale status, restores continuity and renders only changed projections.
4. Two clients edit a shared task offline. One receives a conflict. A forced lost acknowledgment is reconciled without a duplicate effect. Restarting never loses the pending record.
5. The same query code works with a normal async function, a custom provider and an optional reference server. Removing monitoring does not affect results.
6. An observer can explain a slow screen using timing and counters without exposing the underlying data. A new account sees no cached private values from the previous account.

## 17. Technical references

These primary sources inform implementation. The package contracts, timing targets, wire format and release sequence above are project proposals. Recheck version-dependent details when pinning dependencies.

| Source | What to verify |
|---|---|
| [Dart pub workspaces](https://dart.dev/tools/pub/workspaces) and [publishing packages](https://dart.dev/tools/pub/publishing) | Native workspace resolution, package metadata and release dry runs |
| [Dart concurrency](https://dart.dev/language/concurrency) and [Flutter isolates](https://docs.flutter.dev/perf/isolates) | Asynchronous I/O, isolate boundaries and browser execution |
| [Flutter offline-first guidance](https://docs.flutter.dev/app-architecture/design-patterns/offline-first) | Repository ownership and local versus remote read and write paths |
| [Flutter performance practices](https://docs.flutter.dev/perf/best-practices) and [DevTools extensions](https://docs.flutter.dev/tools/devtools/extensions) | Lazy rendering, rebuild scope, frame profiling and tooling integration |
| [Drift stream queries](https://drift.simonbinder.eu/dart_api/streams/) | Reactive invalidation scope and external writes |
| [Binance Spot stream documentation](https://github.com/binance/binance-spot-api-docs/blob/master/web-socket-streams.md#how-to-manage-a-local-order-book-correctly) | Public example of snapshot alignment and gap recovery. Its private mobile architecture is outside this specification |
| [HTTP semantics, RFC 9110](https://www.rfc-editor.org/rfc/rfc9110.html) | Idempotent methods, conditional requests and response semantics |
| [OWASP logging](https://cheatsheetseries.owasp.org/cheatsheets/Logging_Cheat_Sheet.html) and [REST guidance](https://cheatsheetseries.owasp.org/cheatsheets/REST_Security_Cheat_Sheet.html) | Data minimization, endpoint authorization and safe error handling |
| [TraceLens](https://pub.dev/packages/tracelens) and [existing DataFlow package](https://pub.dev/packages/dataflow) | Check public bridge capabilities and avoid a naming collision |

**Completion standard.** Finish the ecosystem when the applicable release gates and six demonstrations are reproducible from a clean checkout. Keep experimental targets and unavailable integrations visible in the support matrix. The first task remains the shared-read regression test in section 1.

