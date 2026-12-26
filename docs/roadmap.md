# Roadmap and status

Maintainer document. Do not link to it from public text.

**Now:** M2 is built and waits for review. **Next:** M3, after approval. It
starts with a spike: can our tables join an app's own Drift database, with the
app's migrations and transactions?

| ID | Adds | New packages | Status |
|---|---|---|---|
| M0 | Workspace, repository files, checks, CI, command-line example | `headwater_core`, `headwater` | Done locally. CI has not run |
| M1 | Scope, keys, clock, cancellation, memory cache, shared requests, stale-while-revalidate | | Done locally |
| M2 | All read modes, scheduler, deadlines, retries, polling, tags, basic mutations. Developer preview | `headwater_dio`, `headwater_testing` | Done locally |
| M3 | Disk cache, app-owned database, widgets. Starts with a spike on adding our tables to an app's Drift database | `headwater_drift`, `headwater_flutter` | |
| M4 | Paging, normalized records, optimistic edits. Flutter preview | `headwater_entities` | |
| M5 | Live topics, gap recovery, bounded buffers. Live preview | `headwater_realtime` | |
| M6 | Outbox, commands, groups, conflicts, `examples/pos_register`. Offline preview | `headwater_sync` | |
| M7 | DevTools, TraceLens bridge, adaptive policies, profiling | `headwater_devtools`, `headwater_tracelens` | |
| M8 | Protocol v1, fixtures, Node.js SDK | server project | |
| M9 | Dart server SDK, conformance runner | server package | |
| M10 | Platform hardening, API audit, stable releases | | |

Exit tests are in section 15 of the [spec](archive/original-spec.md), as
corrected by [ADR 2](adr/0002-spec-corrections.md).

## Evidence: M2, 2026-12-26

Same machine and SDKs as below. Dio 5.9.0 and 5.11.1.

| Requirement | Evidence in `packages/headwater/test` |
|---|---|
| Policy matrix | `read_modes_test.dart`: 7 modes with 4 cache states. The 4 that can fail on the network also run offline |
| T06, limits and priority | `scheduler_test.dart`, with 60 random seeds |
| Deadlines, retries, signing in | `retry_test.dart` |
| Partial batches, cycles, polling, reconnect, tags | `live_reads_test.dart` |
| Online writes | `mutation_test.dart` |
| HTTP against a local server | `packages/headwater_dio/test/dio_test.dart` |

- `dart run tool/check.dart`: all 15 steps pass, in about 20 seconds.
- 18 bugs planted in scratch copies were each caught. One, a lane that sends in
  the wrong order, was missed at first and led to a new test.
- The Dio tests pass with Dio 5.9.0, the lowest allowed version.
- Outside consumer: runs with `meta` 1.16.0 and Dio 5.9.0 and with the newest,
  and compiles for web.
- `dart pub publish --dry-run` on copies without `publish_to`: 0 warnings for
  all four packages.

## Evidence: M0 and M1, 2026-12-26

macOS 27.2 (arm64), Flutter 3.50.4, Dart 3.14.4, Node.js 24.21.0.

| Requirement | Evidence in `packages/headwater/test` |
|---|---|
| First slice, spec section 1 | `shared_read_test.dart`, first test |
| T01, T02, T18 | `shared_read_test.dart`, and `query_key_test.dart` in core |
| T03 | `freshness_test.dart` |
| T04, in memory | `fencing_test.dart`, `changeScope` group |
| T05, in memory | `fencing_test.dart`. Only request against request. Live updates, patches and revisions need M4 and M5 |
| Random interleavings | `random_model_test.dart`, 300 seeds of 80 steps |

- `dart run tool/check.dart`: all 11 steps pass, in about 10 seconds.
- Six bugs planted in scratch copies were each caught: no late-result fence, no
  replacement after invalidate, no detach on scope change, leaked watcher, no
  maximum age, and ignoring time asleep.
- Outside consumer: runs with `meta` 1.16.0 and the newest, and compiles for web.
- `dart pub publish --dry-run` on a copy without `publish_to`: 0 warnings for
  both packages.

## Open

- CI has never run. It needs the GitHub repository. Windows, Linux and Dart
  3.10.0 are therefore untested.
- Web is tested in Node.js, not in a browser. No device has been tested.
- The Dio adapter has not run in a browser. Only its failure mapping is tested in
  Node.js.
- Invalidating faster than a request completes keeps restarting it. Revisit when
  live updates arrive in M5.
- Writes are lost when the app stops, until M6.
- Package names are not reserved until they are published.
