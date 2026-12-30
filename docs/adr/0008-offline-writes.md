# ADR 8: Offline writes

Status: accepted, 2026-12-27.

## Package and store

- `headwater_sync` depends on `headwater`. Requests run through the client, so
  they share its limits, sign-in and scope fence. The engine is a
  `ClientExtension`, like the live hub.
- `DurableSyncStore` is in core. Stores only save and find rows. All rules are in
  the engine, except which entries may be sent now: that must be one query, or a
  long outbox would be read each time. The contract suite compares it with the
  one in `MemorySyncStore` on random data.
- The Drift store takes SQLite's write lock before it reads. It waits up to five
  seconds for another connection. Drift itself takes the lock first since 2.34.0,
  which is therefore the lowest allowed version.
- Another connection that reads makes SQLite refuse the commit, unless the
  database uses WAL. SQLite then leaves the transaction open and Drift rolls it
  back, so the store runs all of it again within the same five seconds. Trying
  only the commit again is not possible through Drift. Work passed to a store must
  therefore allow a second run. Its own errors are final, and so is a failed
  rollback, because then nobody knows what was kept. The store does not set
  `busy_timeout` or WAL. The app owns the database.
- Tables of an unknown version are refused and never dropped. A cache may be
  dropped, unsent sales may not.

## Entries

- The ID belongs to the entry, not to each operation. ADR 3 said the latter, but
  then a server could remember half a group.
- What is saved is a name, a version and JSON. Closures cannot survive a restart.
- Each change depends on one record only, so a record can be shown again without
  reading others.
- What is shown is saved too. Reading stays simple, and `project` can copy it to
  an app's tables in the same transaction.

## When a write is repeated

| What happened | Then |
|---|---|
| It never left the device | Try again, as often as needed. This does not count as sent |
| The answer was lost, and the server has receipts | Repeat with the same ID until `remembersFor` is over |
| The answer was lost, no receipts, but `lookUp` | Ask, then repeat or finish |
| The answer was lost, and nothing can tell | `uncertain`. A person decides |
| An error that normally repeats, such as 500 | As above, at most five times |

`remembersFor` counts from the first sending. Wall-clock time is used, so a clock
that is moved back can stretch it.

A new decision, such as keeping mine in a conflict or trying a refused write
again, makes a new entry with a new ID. The server may remember the old one.

## Not counting a write twice

The effect of a write can arrive in the answer, in a pulled page or over a live
connection, in any order. Each entry notes the records whose accepted data
already has its effect, and is left out when those are shown. An accepted write
whose records did not come yet stays on top until a full read that began after the
answer.

A server can also accept a write first and change its records later. The adapter
says so with `isEffectPending`. A full read then proves nothing, so only a record
that names the write ends its preview. A time limit of ten minutes keeps a
missing name from hiding the server's data forever. The other choice, to wait
without an end, would do that. After a complete new download within this time, a
record that has the effect without naming it counts twice until the limit.

`effectsOf` names a write without proving that the server has all of it. It is
apart from `writes`, because most servers save a write as a whole, and there one
record is enough to know that a lost answer was a yes.

An old receipt can hold an old record. Revisions keep it from replacing newer
data, also in a copy that is still being collected.

## Conflicts

- Only operations that ask for it compare revisions. A sale does not need to.
- Edits made one after the other form a line. When the server accepted one, the
  next goes on from its result. Only the next is changed, not the whole line.
- If only the effect arrived but not the answer, the result is known for sure only
  when it is the very next revision. Otherwise somebody else may have been in
  between, and the server's comparison decides.
- `mergeFields` compares with the version the edit was made on. A removed record
  always goes to a person, unless theirs wins.
- Automatic rules stop after five rounds, so that two devices cannot fight
  forever.

## Not solved

- After a crash while sending, the entry waits until its reservation ends, 45
  seconds after it began. A second process could still be sending it.
- Using the engine inside a transaction of the app waits for that transaction.
  `project` is the way to change both at once.
- A power loss can take the last commits if the app opened SQLite with
  `synchronous = NORMAL` and WAL.
- If a server checks revisions but returns no records, an edit made on top of an
  unanswered one is a conflict, or gets merged.
- Removed records keep a small row until the next full read.
- A sale between two edits of the same record can lead to a question that a more
  exact history would avoid. It never leads to a lost change.
