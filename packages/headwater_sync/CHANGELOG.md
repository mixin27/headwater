## 0.1.0-dev.2

**Changes your code may need**

- `SendResult` has two new cases, `SendPostponed` and `SendUncertain`. If you
  `switch` over all cases, add them.

**New**

- Say that a server applies an accepted write later, with
  `SendAccepted.isEffectPending`. `SyncPolicy.maxEffectDelay` limits the wait.
- Name the write that changed a record with `RemoteRecord.effectsOf`, if the
  server may not have all of that write yet.
- Keep the writes of a refused request with `SendPostponed`, for example if the
  app is too old. `SyncStatus.failure` has the reason.
- Mark a write as uncertain at once with `SendUncertain`.
- Follow a complete download with `SyncStatus.downloads` and `PullPage.total`.

**Fixed**

- If an adapter reports a lost connection for each write, they are sent together
  when it is back. Before, each one waited by itself.
- If an adapter reports an expired sign-in for each write,
  `ClientConfig.onUnauthenticated` is called.
- When reading works again after a lost connection, sending goes on at once, and
  the other way round.
- A write that came due while the engine went to rest is no longer missed.
- A server that keeps refusing its own cursors no longer causes downloads without
  a pause.
- `SyncEngine.close` waits for reads that a listener began.

## 0.1.0-dev.1

- Save writes on the device and send them with `SyncEngine`. They survive a
  restart and show at once.
- Describe actions with `SyncOperation`, and changes to fields with
  `RecordEdits`.
- Send several operations as one with `addGroup`, and in sequence with `after`.
- Repeat a write only if the server can recognize it. Otherwise it is looked up
  or ends as uncertain.
- Settle conflicts by rule with `OnConflict`, or ask with `resolve` and
  `replace`.
- Read changes page by page with `SyncFeed`, and rebuild when a cursor is too
  old.
- Follow records, unsent writes and progress with `watch`, `watchAll`,
  `watchOutbox`, `watchStatus` and `query`.
- Let a server find conflicts itself, with `OutboxEntry.checkedRevisions`.
- If the server cannot handle one write now, only that one waits.
- Copy records to your app's own tables with `SyncCollection.project`.
