# ADR 9: Diagnostics and adaptive policies

Status: accepted, 2026-12-27.

## Events

- `DataEvent` got numbers for the request (`trace`), the request that needed it
  (`parent`) and the query, plus the cause, the try, a reason and a count. The
  numbers are counters of one client. They are not derived from keys, not even
  as a hash, because a hash of a short key can be guessed.
- `DataFailure.reason` is a fixed word for each kind of failure. The code that a
  server sends in `RejectedFailure.code` is never used, because it is text from
  outside.
- `fetchSent` and `mutationSent` are new. The time between needing and sending a
  request is the time in the queue, and it could not be told from a slow server
  before.
- A group can be the name of a host, so diagnostics show a number instead.
- Labels, type names and names of record types, operations and feeds are shown.
  The developer wrote them in code.

## Inspection

- `Inspectable` is in core, so the client, the entity store, the live hub and the
  sync engine describe themselves, and tools need none of these packages.
- It holds plain maps and not types. DevTools runs in another process and may
  have another version, so it shows what it gets.
- At most 500 queries are listed. The totals are always right.

## DevTools

- The source of the extension is in `devtools_extension`, outside the workspace,
  because its dependencies need a newer SDK. The compiled one is about 44 MB. It
  is not in git. It must be built before publishing, see
  [CONTRIBUTING.md](../../CONTRIBUTING.md), and `.pubignore` includes it.
- The app answers four methods, `ext.headwater.hello`, `events`, `state` and
  `record`. The last one only starts, stops and clears a recording.
- The release build is decided by a constant, so the compiler removes the code. A
  test compiles a release build and searches it for the method names.
- An unknown version of the methods is refused with a message.

## TraceLens

Checked version: 1.0.0, the newest on pub.dev on 2026-12-27. Its public `begin`,
`end` and `instant` are enough, so there is a bridge. No private API is used, and
no hook is missing. Two limits:

- TraceLens has its own clock. A span starts when the observer hears of it, which
  is a microtask late.
- TraceLens records nothing in release builds.

Unsent writes of `headwater_sync` are moments and not spans, because they can
wait for days.

## Adaptive policies

Each is replayed in `benchmarks/bin/policies.dart` against the fixed policy. All
are off by default.

| Policy | Metric | Result |
|---|---|---|
| `EvictionPolicy.leastUsed` | Reads from memory, at most 256 unused queries | Better in all three workloads, by 1 to 3 points |
| `ClientConfig.adaptsToServer` | Refused requests, at 10 allowed a second | 140 instead of 770. 8 of 400 reads fail instead of 200 |

- `leastUsed` keeps the order of last use and gives a popular query another round
  with half of its count. It keeps nothing about queries that are gone, so the
  memory limit stays the same.
- `adaptsToServer` halves a group's limit for a 429 or 503 and raises it by one
  after about as many successes as the limit. Only requests sent after the last
  change count, or one burst would lower it several times. It does not use
  response times, because a slow phone network looks like a busy server.
- `releaseMemory` is a call and not a policy. `DataClientScope` makes it when the
  system reports low memory.

Not built:

- Weights for size. The client does not know how big a value is without encoding
  it, which costs more than it saves for the sizes in question.
- Predicting what to load. Pages already load ahead, and `prefetch` takes hints
  from the app. A prediction needs real usage to be measured, and synthetic
  workloads only show what was put into them.
