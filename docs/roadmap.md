# Roadmap and status

Maintainer document. Do not link to it from public text.

**Now:** M10 is built and waits for review. Nothing is published. CI passes.
**Next:** the maintainer decides on the versions. See [releasing](releasing.md).

| ID | Adds | New packages | Status |
|---|---|---|---|
| M0 | Workspace, repository files, checks, CI, command-line example | `headwater_core`, `headwater` | Done locally |
| M1 | Scope, keys, clock, cancellation, memory cache, shared requests, stale-while-revalidate | | Done locally |
| M2 | All read modes, scheduler, deadlines, retries, polling, tags, basic mutations. Developer preview | `headwater_dio`, `headwater_testing` | Done locally |
| M3 | Disk cache, app-owned database, widgets. Starts with a spike on adding our tables to an app's Drift database | `headwater_drift`, `headwater_flutter` | Done locally |
| M4 | Paging, normalized records, optimistic edits. Flutter preview | `headwater_entities` | Done locally |
| M5 | Live topics, gap recovery, bounded buffers. Live preview | `headwater_realtime` | Done locally |
| M6 | Outbox, commands, groups, conflicts, `examples/pos_register`. Offline preview | `headwater_sync` | Done locally |
| M7 | DevTools, TraceLens bridge, adaptive policies, profiling | `headwater_devtools`, `headwater_tracelens` | Done locally |
| M8 | Protocol v1, fixtures, Node.js SDK | `headwater_protocol`, `server/node` (npm: `headwater-server`) | Done locally |
| M9 | Dart server SDK, conformance runner | `headwater_server`, `headwater_conformance` | Done locally |
| M10 | Platform hardening, API audit, release steps | | Done. CI passes, nothing is published |

Exit tests are in section 15 of the [spec](archive/original-spec.md), as
corrected by [ADR 2](adr/0002-spec-corrections.md).

## Evidence: more answers for an adapter, 2026-12-30

Same machine and SDKs as below. For `0.1.0-dev.2` of `headwater_sync` and
`headwater_dio`, not published yet. New API: `SendPostponed`,
`SendUncertain`, `SendAccepted.isEffectPending`, `RemoteRecord.effectsOf`,
`SyncPolicy.maxEffectDelay`, `SyncStatus.downloads`, `PullPage.total`, and `method`
and `data` of `fetchQuery`. A `switch` over `SendResult` in an app needs two more cases.

| Requirement | Evidence in `packages/headwater_sync/test/effects_test.dart` |
|---|---|
| Stock is right at every moment if a server saves sales in parts, applies them late and loses answers | `the stock is right at every moment`, 60 seeds of 25 steps |
| An effect that never comes ends after the limit, also after a restart or with a wrong clock | `the wait ...`, `a clock that was wrong ...` |
| A refused request keeps its writes and says why | Group `a request that is refused` |
| Progress of a download, also after a restart | Group `a download` |

- `dart run tool/check.dart`: all steps pass.
- Eight bugs planted on purpose: six were caught at first, and all after two more tests.
- `benchmarks/bin/outbox.dart`, compiled, four runs each in turn: 12.7 to 13.2 seconds
  to send 10,000 edits, and 12.9 to 13.4 before the change.
- With 2,000 accepted writes whose effect is waited for, one more write with a sync
  takes 20 to 22 ms instead of 16 to 17.
- With the versions raised: `dart run tool/check.dart` and `--suite browser` pass, and
  `dart pub publish --dry-run` of both packages, in a clone, has 0 warnings.
- Not run: tests with PostgreSQL. Not tested: a phone, and a real backend.

## Evidence: fixes in `headwater_sync` after use in an app, 2026-12-30

Same machine and SDKs as below. `0.1.0-dev.1` does not have them, `0.1.0-dev.2` does.

| Was wrong | Evidence in `packages/headwater_sync/test` |
|---|---|
| No connection, reported by the adapter for each write, made every write wait by itself | `failure_test.dart`, group `that the adapter reports for each write` |
| An expired sign-in, reported in the same way, was not renewed | The same group |
| Reading worked again, but writes kept waiting, and the other way round | `failure_test.dart`, `ends the wait for ...` |
| A write that came due while the engine went to rest was missed | `failure_test.dart`, `... going to rest is not missed` |
| A server that refuses a cursor right after a download caused downloads without a pause | `pull_test.dart`, `a server that forgets at once ...` |
| `close` did not wait for reads that a listener began | `scope_test.dart`, `closing waits for reads ...` |

- Each test failed before the change.
- `dart run tool/check.dart`: all steps pass, in about two minutes.
- Six runs with three writes made offline, against a local server: they arrived 10 to
  26 seconds apart before, and together now. The first one still waits for the next
  try, 8 to 25 seconds here and up to `maxDelay`, unless the app calls `revalidate`.
- Not tested: a phone, and a real backend.

## Evidence: documentation site, 2026-12-28

Same machine and SDKs as below. [site.md](site.md) says how it is deployed.

| Requirement | Evidence |
|---|---|
| Pages and links | `dart run tool/check.dart --suite site`: 33 pages, no broken link. Two links broken on purpose were found |
| Code in the guides | `site/snippets` is analyzed, and its tests pass. Node.js code comes from `server/node/example`, which is type-checked |
| Demo | `examples/market` built for the web and used in a Chromium browser: prices move, and it recovers from lost messages and a broken connection |
| Published packages | `headwater`, `_dio`, `_sync` and `_drift` install from pub.dev in a new project, and a small program with `headwater` runs |

- CI passes on `884cb00`. Its site job has no Flutter and gets it in a minute.
- Deployed at `headwater.kyawzayartun.com`: all 32 pages in the sitemap load, an unknown
  address gives a 404, and the demo runs without errors.
- Not tested: other browsers.

## Evidence: M10, 2026-12-27

Same machine and SDKs as below. Decisions:
[ADR 12](adr/0012-public-api-and-releases.md).

| Requirement | Evidence |
|---|---|
| All applicable tests | `dart run tool/check.dart`: all 46 steps pass with PostgreSQL 18.6 |
| Browser | `dart run tool/check.dart --suite browser`: 11 packages pass in Chrome |
| Android | The integration tests of `feed`, `market`, `offline_catalog` and `pos_register` pass on an emulator with API 35 and, on 2026-12-28, on a Samsung Galaxy S21 Ultra with Android 15, as debug builds |
| API audit | `docs/api` holds the public API of each Dart package, and the `api` step fails if it changes |
| Supported targets | `COMPATIBILITY.md` says for each package where tests ran, and where it is only expected to work |
| Release checks | `dart run tool/release.dart`: the dry run passes for all 14 packages. Run in a clone with these changes committed |

- `pos_register` first failed on Android. Its test did not wait long enough after a
  crash while sending, which takes up to 45 seconds, and it expected the refreshed list
  as soon as the status showed. Only the test changed. It has passed once on Android
  since then.
- The first CI run, 2026-12-28, failed on all three jobs. Flutter 3.38.0 has a beta of
  Dart 3.10, which our packages refuse, so the lowest is 3.38.1 now. The rest were
  faults of tests: one checked a failure too early, and three did not suit Windows.
  The fourth run passed.
- Two later runs failed, each on one job. One was a real fault: after five lost
  connections, a single unknown error ended a sale as `uncertain`, because
  `maxAttempts` counted all attempts and `headwater_dio` did not know a reset that
  `dart:io` reports as a bare `OSError`. Both are fixed. Under load, the crash test of
  `servers_test.dart` with the Dart server failed 9 of 96 times before and none of 96
  after. The other was a benchmark that took over 30 seconds.
- The crash test of `headwater_sync` had used the SQLite of macOS, not that of the
  `sqlite3` package. It uses the right one now, and passes.

## Evidence: M9, 2026-12-27

Same machine and SDKs as below. Decisions:
[ADR 11](adr/0011-dart-server-and-conformance.md).

| Requirement | Evidence |
|---|---|
| First test | `headwater_conformance` passes the Node.js server, killed during work, with PostgreSQL. It finds 33 of 46 bugs planted there. The other 13 cannot be seen from outside, or are in what the shop does beyond the protocol. Its README names the important ones |
| Same fixtures and failures on both services | The same command passes both: 18 fixtures and 14 other checks. In `tool/check.dart` |
| Same client on both | `servers_test.dart` in `headwater_protocol`: 12 tests for each server, with lost answers, crashes, lost access and 100 devices that connect again |
| Mixed results, expired cursors, lost permissions | Fixtures, on both |
| Pages while others write | `reading-while-writing` and `reading-while-dropping`, on both |
| One database for both servers | `shared_database_test.dart`: receipts, cursors and hints of one are good for the other, and 40 copies of a sale on both at once happen once |
| Own tables, lost commits | `postgres_test.dart` in `headwater_server` |
| Guide for other languages | `protocol/v1/IMPLEMENTING.md`. Nobody has followed it yet |
| Planted bugs in the Dart server | 48. The runner and the server's own tests find 46, two of them only after new tests. The others change nothing that breaks the protocol: a page that is longer than asked, and a hint without content that is not sent |

Bugs found and fixed:

- Node.js server: if PostgreSQL ended during a commit, the device was told that nothing
  was saved. Now the result is `unknown`.
- Tests: schemas of one database hear each other's hints, so a test of hints could pass
  because of another test. Each test now has a database of its own.
- Runner: `same-content` passed if a server answered nonsense twice.

Found here and fixed afterwards: in `headwater_drift`, `DriftSyncStore.write` could fail
with "database is locked" at the commit, if another connection to the file, such as one of
a background task, read at that moment. Now the store runs the whole transaction again,
for up to five seconds. See [ADR 8](adr/0008-offline-writes.md).

- Drift 2.34.0 and 2.36.0 roll back after a failed commit. If that fails too, the write is
  not repeated.
- `a write waits and is saved once` in `sync_store_test.dart` failed before the fix. The
  other connection stops reading only after a commit was refused.
- `a write that the store runs again counts once` in `outbox_test.dart`. All 111 tests of
  `headwater_sync` also passed in a copy where every write ran twice.
- `sync_store_test.dart` passed 30 times in a row, with a load average of about 85 on 8
  cores. `dart run tool/check.dart`: all 45 steps pass with PostgreSQL 18.6.
- A connection that reads for longer than five seconds still makes the write fail, and
  nothing is saved. Not tested: `sqflite` and web executors with two connections.

`DriftCacheStore` did not wait at all, so a locked database could leave an outdated copy
for the next start. Now it waits in the same way. The seven tests in the group `waits while
another connection` in `cache_store_test.dart` failed before. A client still gives up
after its `storeTimeout`.

- Both store test files passed 30 times in a row, with a load average of about 144 on 8
  cores. `dart run tool/check.dart`: all 45 steps pass with PostgreSQL 18.6.

PostgreSQL: 18.6 for everything, 16 and 17 for the tests of both servers.

Not tested: PostgreSQL 13 to 15, a proxy or pooler in front, TLS to the database, the
runner on Windows and Linux, Dart 3.10, and long runs.

- `dart run tool/check.dart`: all 45 steps pass with PostgreSQL, in about 2 minutes.
  The time is mostly the check that a quiet stream stays alive.
- `dart pub publish --dry-run` for both packages: no warnings.

## Evidence: M8, 2026-12-27

Same machine and SDKs as below, Node.js 24.21.0, PostgreSQL 18.6. Decisions:
[ADR 10](adr/0010-sync-protocol.md).

| Requirement | Evidence |
|---|---|
| First test | The 18 fixtures (93 steps) in `protocol/v1/fixtures`: `fixtures.test.ts` in memory and in PostgreSQL, `fixtures_test.dart` for the client |
| Replay after a restart | `node_server_test.dart` (now `servers_test.dart`): two tills sell while the server is killed 8 times. Each sale counts once, and both tills have all of them |
| Expired cursor, lost access, mixed results | Fixtures, and `node_server_test.dart` against the process |
| Poor connection | A quarter of the requests and a quarter of the answers are lost, 5 seeds. Repeated 60 times without a failure |
| The same write at the same time | `postgres.test.ts`: many copies on two servers happen once |
| Paging while others write | `postgres.test.ts`: 150 writes at the same time, no change is skipped |
| Connection lost at the commit | `postgres.test.ts`: before and after it, the result is `unknown`, and the next try is right |
| Many devices connect again | 100 followers after a restart: half of them need more than a second |
| Random histories | 300 seeds in memory, 40 in PostgreSQL |
| Planted bugs | 54 in the server, client and engine. 8 were missed at first. Tests were added for 5. One was hidden by an option of the script that planted them, and two change nothing that can be seen: a page that is longer than asked, and a check that repeats what cancelling does |

Found on the way: a connection that broke in the middle of an answer counted as an
error of the source in `headwater_dio`. After five attempts, sales became
`uncertain`. Under load, about half of the runs of the crash test showed it. After
the fix, 18 of 18 pass.

Not tested: a proxy or pooler in front, PostgreSQL before 18, Node.js 22, Express
itself (only a request whose body was read before), and long runs.

- `dart run tool/check.dart`: all 40 steps pass with PostgreSQL, in about 105 seconds.

## Evidence: M7, 2026-12-27

Same machine and SDKs as below. Decisions:
[ADR 9](adr/0009-diagnostics-and-adaptive-policies.md).

| Requirement | Evidence |
|---|---|
| First test | `panel_test.dart` in `devtools_extension`: the reason for each load is on screen, private data is not |
| T16 | `privacy_test.dart` in `headwater_devtools`: one secret in scope, keys, tags, groups, values, validators, errors, server codes, live events and write IDs. It is not in events, reports, DevTools answers or printed text. An observer that throws changes no result. `observer_test.dart` in `headwater_tracelens` for its snapshot |
| No debug endpoint in production | `release_test.dart`: a compiled release build records nothing, and the method names are not in it |
| Without Flutter | `DataReport.toText` and `toJsonText`, shown by the example of `headwater_devtools` |
| DevTools | The example with `--watch`, opened in the real DevTools of Dart 3.14.4: requests, details and queries. A bar that was missing there was fixed later, and that is only checked by a widget test |
| TraceLens | 1.0.0 through its public API. No hook is missing |
| Adaptive policies | Two, off by default. Replayed in `bin/policies.dart` |
| Scrolling | Profile builds on macOS, below |

Reads of 1 KiB values, `bin/reads.dart` with `dart run`, 100,000 reads from
memory and 5,000 from disk after a warm-up:

| | Median | 95% within | 99% within |
|---|---|---|---|
| Memory | under 1 µs | 1 µs | 1 µs |
| Memory, while recording | 1 µs | 1 µs | 3 µs |
| SQLite file, in the system's file cache | 26 µs | 41 µs | 106 µs |

With events, a read from memory costs 1.13 µs, and 1.23 µs while recording. 1,000
readers cause one request. After 60,000 listeners nothing is left, and the
process stays at 310 MB in each round. This takes seconds, not hours.

Policies, `bin/policies.dart`, median of 5 seeds for reads from memory:

| | Fixed | Adaptive |
|---|---|---|
| Popular products | 55.7% from memory | 58.6% |
| Popular products and scrolling | 29.3% | 31.4% |
| Popularity that changes | 54.5% | 55.7% |
| 400 reads, server allows 10 a second | 770 refused, 200 failed, 19.4 s | 140 refused, 8 failed, 52.6 s |
| 400 reads, no limit | 8.0 s | 8.0 s |

The fixed limit ends early only because half of the reads give up. Without any
refusal, 400 reads need 40 s.

Scrolling in profile builds on macOS at 120 Hz, 8.33 ms for each frame:

| | Frames | Too long | Build, 99% within | Draw, 99% within |
|---|---|---|---|---|
| `examples/market`, no trades | 2,484 | 0% | 1.13 ms | 0.87 ms |
| `examples/market`, 1,000 trades/s | 2,473 | 0% | 1.27 ms | 0.76 ms |
| `examples/feed`, pages load and are saved | 4,877 | 0% | 1.33 ms | 0.91 ms |

- `dart run tool/check.dart`: all 34 steps pass, in about 95 seconds.
- 47 bugs planted in scratch copies. All are caught, 6 of them only after new or
  stricter tests. Two others could not be built as meant, because a `QueryKey`
  does not give out its content. They leak the user instead.
- Bugs found and fixed: a poll that seemed to belong to a request that had ended
  long ago, a prefetch that looked like a normal read when the disk was checked
  first, and bars without a height in DevTools.
- `FakeClock` now runs timers in the zone that created them, like real ones. It
  hid the first of these bugs.
- `dart pub publish --dry-run` on copies without `publish_to`: 0 warnings for the
  two new packages and for `headwater_core`, `headwater` and `headwater_flutter`.
  `headwater_devtools` is 13 MB with the compiled extension. The code in the new
  README parts was compiled.

## Evidence: M6, 2026-12-27

Same machine and SDKs as below. Decisions: [ADR 8](adr/0008-offline-writes.md).
Tests are in `packages/headwater_sync/test` unless stated.

| Requirement | Evidence |
|---|---|
| T10 | `crash_test.dart`: a real process that sells without a pause into a SQLite file, killed with SIGKILL 12 times, also right after the server did a sale. Every receipt is on the server once. `pull_test.dart` for pages and cursors |
| T11 | `failure_test.dart`: lost answers with receipts, without them, with `lookUp`, and after the server forgot |
| T12 | `outbox_test.dart` and `conflict_test.dart`: refusals with later writes and dependents. `pull_test.dart`: own changes that come back early, late, or unnamed |
| T13 | `pull_test.dart`, expired cursors: a crash in the middle of the new copy, records made meanwhile, old answers |
| T14 | `failure_test.dart`: a paused worker whose lease was taken over. `scope_test.dart`: another user signs in while a request runs |
| T17 | `outbox_test.dart` and `failure_test.dart` for saves that fail. `sync_store_test.dart` in `headwater_drift`: full disk, damaged file, newer tables, locked database |
| Random runs | `random_test.dart`: two devices, a bad network, crashes, conflicts, expired cursors, five kinds of server, 40 seeds each. One device alone, 60 seeds. 7,200 more were run once with the final code |
| Two devices converge | The random runs, and `examples/pos_register` |
| Example | `examples/pos_register`: two tills, offline sale, power cut, lost answer, price conflict, a server without receipts. One scenario run as a widget test, and on the iOS 27 simulator (iPhone 18 Pro) and macOS |

Benchmark `bin/outbox.dart` with `dart run`, one run: 10,000 edits of 100
records in a SQLite file, one answer in ten lost, 5 restarts.

| | Result |
|---|---|
| Saving one edit | Median 1.3 ms, 99% within 12 ms |
| Sending all | 13.9 s, in 238 requests |
| Highest age of an unsent edit | 19.0 s, with the time to save them all |
| Edits sent again | 1,900 |
| Lost, done twice, or in conflict with itself | None |

- `dart run tool/check.dart`: all 30 steps pass, in about 95 seconds.
- 61 bugs planted in scratch copies. 57 are caught, 8 of them only after new or
  stricter tests. The other four are harmless, because each has a second guard
  behind it.
- Bugs found and fixed by the new tests: an old receipt that replaced a newer
  record while a new copy was collected, edits that were a conflict with an own
  earlier edit whose answer was lost, a write that counted twice for a while when
  it arrived during a new copy, and a sale that failed because another connection
  held the database for a moment.
- With Drift 2.32.0, two connections could still fail at a commit, because Drift
  took the write lock late. The lowest allowed version is now 2.34.0, and its
  tests pass.
- The benchmark did not end within 100 seconds at first. SQLite used the wrong
  index for two statements, and each answer changed all later edits of a record.
- `dart pub publish --dry-run` on copies without `publish_to`: 0 warnings for
  all nine packages. The code in the new README was compiled.

## Evidence: M5, 2026-12-27

Same machine and SDKs as below. Decisions: [ADR 7](adr/0007-live-topics.md).

| Requirement | Evidence |
|---|---|
| T05, live | `records_test.dart` in `headwater_realtime`: a live change, a removal and an unversioned change against a slow response |
| T08 | `recovery_test.dart`, with the spec's fixture of events 100 to 104. `random_test.dart`: 400 seeds for each kind of topic, with loss, repeats, reordering, drops, stale loads and full buffers |
| T09 | `pressure_test.dart`: newest values, ordered events, pausing, bytes, the limit for all topics, a feed that saves slowly |
| T12, real echo | `records_test.dart`: the echo of A comes first, then A is refused, B stays |
| T15, live | `lifecycle_test.dart`: 200 rounds with paused listeners. `live_test.dart` in `headwater_flutter` |
| Real WebSocket | `web_socket_test.dart`, local server with lost messages and broken connections |
| Preview app | `examples/market`: 1,000 trades/s with loss, a broken connection and a server that refuses, while scrolling. One scenario run as a widget test, and on the iOS 27 simulator (iPhone 18 Pro) and macOS |

Benchmark `bin/live.dart` with `dart run`, one run. Two events per trade, one
message in 2,000 lost. The 10 minutes are simulated time, not a real soak.

| | Result |
|---|---|
| 10 min at 1,000 trades/s | 1,200,000 events, 2.3 µs of work each |
| 10 s at 10,000 trades/s | 200,000 events, 2.6 µs each, about 5% of a core |
| Lost messages | 690. 270 gaps in the ordered topic, all recovered |
| Ordered value out of date after a gap | Median 400 ms, 99% within 1.2 s, with loads of 100 ms |
| Ordered value wrong | At no moment, in about 5,300 states |
| Most events waiting | 4,097 in one topic |
| Longest wait in real time at 10,000 trades/s | about 130 ms, with updates every 100 ms |

- `dart run tool/check.dart`: all 26 steps pass, in about 45 seconds.
- 63 bugs planted in scratch copies. 61 are caught, 3 of them only after new
  tests. One of the others is harmless, because a closed connection has no
  handlers left. The other showed a branch that was not needed. It is gone.
- Bugs found and fixed: a request that was restarted for as long as
  invalidations came faster than answers, and a check during gaps that took five
  times longer than the rest of the work.
- `dart pub publish --dry-run` on copies without `publish_to`: 0 warnings for
  all eight packages. The code in the new README parts was compiled.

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

- CI passes on Linux and Windows, also in Chrome, and with the lowest Flutter. That
  job leaves out `headwater_tracelens`, because `tracelens` 1.0.0 needs
  `meta` 1.19 and Flutter pins an older one before 3.47. A lower limit in TraceLens
  would end that.
- The crash test of `headwater_sync` runs only with Dart 3.14 or later. Before, `dart
  build cli` left out SQLite, which is a dev dependency there. In an app it is not.
- `headwater_flutter` has not run in a browser. Of the browsers, only Chrome was used.
- The only physical device used is one Android phone, with debug builds. No iPhone yet.
- `TickerMode.of` is deprecated. Replace it when the lowest Flutter is 3.41.
- `flutter_test` holds `test` back for the whole workspace.
- Clients or isolates that share one store are not coordinated.
- Events are applied on the isolate of the app. ADR 7 has the numbers.
- Live topics have not run against a real backend or for hours. Server-sent events have
  not run in a browser.
- Profile builds were measured on a fast computer only, not on a phone.
- The compiled DevTools extension is not in git. Build it before publishing.
- The DevTools extension has not been opened from a Flutter app or an IDE.
- Offline writes have not run against a real backend or in a background task. Two engines on one file are tested only in one
  process and with two connections.
- `ADR 8` lists what offline writes do not solve, such as the wait of up to 45
  seconds after a crash while sending.
- Package names are not reserved until they are published.
