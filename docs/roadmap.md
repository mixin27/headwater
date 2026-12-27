# Roadmap and status

Maintainer document. Do not link to it from public text.

**Now:** M4 is built and waits for review. **Next:** M5, after approval. Its first
test: a topic that misses messages while disconnected reports the gap, loads the
current state, and does not apply an older message afterwards.

| ID | Adds | New packages | Status |
|---|---|---|---|
| M0 | Workspace, repository files, checks, CI, command-line example | `headwater_core`, `headwater` | Done locally. CI has not run |
| M1 | Scope, keys, clock, cancellation, memory cache, shared requests, stale-while-revalidate | | Done locally |
| M2 | All read modes, scheduler, deadlines, retries, polling, tags, basic mutations. Developer preview | `headwater_dio`, `headwater_testing` | Done locally |
| M3 | Disk cache, app-owned database, widgets. Starts with a spike on adding our tables to an app's Drift database | `headwater_drift`, `headwater_flutter` | Done locally. Not run on Android |
| M4 | Paging, normalized records, optimistic edits. Flutter preview | `headwater_entities` | Done locally. Not run on Android |
| M5 | Live topics, gap recovery, bounded buffers. Live preview | `headwater_realtime` | |
| M6 | Outbox, commands, groups, conflicts, `examples/pos_register`. Offline preview | `headwater_sync` | |
| M7 | DevTools, TraceLens bridge, adaptive policies, profiling | `headwater_devtools`, `headwater_tracelens` | |
| M8 | Protocol v1, fixtures, Node.js SDK | server project | |
| M9 | Dart server SDK, conformance runner | server package | |
| M10 | Platform hardening, API audit, stable releases | | |

Exit tests are in section 15 of the [spec](archive/original-spec.md), as
corrected by [ADR 2](adr/0002-spec-corrections.md).

## Evidence: M4, 2026-12-27

Same machine and SDKs as below. Decisions: [ADR 6](adr/0006-records-edits-and-pages.md).

| Requirement | Evidence |
|---|---|
| T05, records | `store_test.dart` in `headwater_entities`: changes, patches and removals against late responses, with and without revisions |
| T07 | `pages_test.dart` in `headwater`, and `paged_test.dart` in `headwater_flutter` for the visible items while scrolling and flinging |
| T12, with a scripted echo | `edits_test.dart` in `headwater_entities`. A real echo needs M5 |
| Random runs | Records and edits: `random_test.dart`, 200 seeds with and 200 without revisions. Pages: 150 seeds in `pages_test.dart` |
| Selected rows on Flutter | `paged_test.dart`: one change in 100,000 rows builds one row and no list |
| Preview app | `examples/feed`: search, paging, offline restart, a shared author, edits, a Cubit and direct widgets. One scenario run as a widget test, and on the iOS 27 simulator (iPhone 18 Pro) and macOS |

Benchmarks with `dart run`, one run each:

| | Median | 99% within |
|---|---|---|
| Next page of 50 from 1,000,000 SQLite rows, whole step | 388 µs | 2,591 µs |
| Only the SQLite read | 95 µs | 592 µs |
| One change in 100,000 records | 105 µs | 213 µs |

Over 400 pages and back, at most 500 items, 500 records and 10 pages were in
memory, and SQLite used the index without sorting.

- `dart run tool/check.dart`: all 23 steps pass, in about 40 seconds.
- 46 bugs planted in scratch copies. 45 are caught, 8 of them only after new or
  stricter tests. The other one, saving once more on sign-out, is harmless
  because the purge comes after it.
- Bugs found and fixed: a confirmed change that was missing after an offline
  restart, endless loading when the window is smaller than about three screens, a
  list that did not start at its top after a search, and a query whose type was
  fixed as `Object?` by `print(await client.fetch(query))`.
- `dart pub publish --dry-run` on copies without `publish_to`: 0 warnings for
  all seven packages.
- The scenario test of `examples/offline_catalog` failed now and then since M3,
  because a simulated request was still running at its end. Fixed.

## Evidence: M3, 2026-12-26

Same machine and SDKs as below. Drift 2.32.0 and 2.36.0. Spike and decisions:
[ADR 5](adr/0005-disk-and-app-database.md).

| Requirement | Evidence |
|---|---|
| Restart offline shows saved content | `examples/offline_catalog`, one scenario run as a widget test, and as an integration test on the iOS 27 simulator (iPhone 18 Pro Max) and macOS |
| Database mode shows only committed state | `records_test.dart` in `headwater_drift` |
| App's schema still validates | `catalog_test.dart` in the example, with the default options |
| T04, on disk | `storage_test.dart` in `headwater`, store contract suite, and the shop change in the example |
| T15 | `widgets_test.dart` in `headwater_flutter`: 50 screens, off screen, hidden app |
| T16, cache and events | `storage_test.dart`. Data on disk is not encrypted |
| T17, cache part | Failing, hanging and damaged stores in `storage_test.dart` and `cache_store_test.dart`, including a killed process |
| Random runs with restarts | `random_storage_test.dart`, 300 seeds |

- `dart run tool/check.dart`: all 19 steps pass, in about 30 seconds.
- 21 bugs planted in scratch copies are all caught. Three were missed at first
  and led to new tests: a save after the user left, another user's data on
  return, and a new subscription for each build.
- Bugs found and fixed: an outdated disk copy that returned after a failed write,
  and a crash when a client is created in Node.js programs that replace `self`.
- The Drift tests pass with Drift 2.32.0 and sqlite3 3.1.5, the lowest allowed.
- `dart pub publish --dry-run` on copies without `publish_to`: 0 warnings for
  all six packages.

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
- Web is tested in Node.js, not in a browser. Saving on disk has not run on the
  web at all, only compiled.
- Android has not been run, and neither has a physical device.
- Flutter 3.38.0, the lowest allowed, has not been run. Its source was checked
  for the one newer API that the widgets needed.
- `TickerMode.of` is deprecated. Replace it when the lowest Flutter is 3.41.
- `flutter_test` holds `test` back for the whole workspace.
- Clients or isolates that share one store are not coordinated.
- The Dio adapter has not run in a browser. Only its failure mapping is tested in
  Node.js.
- Paging has not been measured in a profile build, so there are no frame times.
- Invalidating faster than a request completes keeps restarting it. Revisit when
  live updates arrive in M5.
- Writes are lost when the app stops, until M6.
- Package names are not reserved until they are published.
