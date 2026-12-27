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
