# Compatibility

What headwater runs on, how far each part is proven, and what an upgrade does to
your code, your saved data and your servers.

## Requirements

| | Lowest | Tested with |
|---|---|---|
| Dart | 3.10 | The lowest and 3.14.4 |
| Flutter, for `headwater_flutter` | 3.38.1 | The lowest and 3.50.4 |
| Flutter, if an app uses `headwater_tracelens` | 3.47 | 3.50.4 |
| Dio, for `headwater_dio` and `headwater_protocol` | 5.9 | The lowest and the newest |
| Drift, for `headwater_drift` | 2.34 | The lowest and the newest |
| Node.js, for `headwater-server` | 22 | 24.21, and 22.14 only for loading it |
| PostgreSQL, for both servers | 13 | 16, 17 and 18 |

## Platforms

"Tested" means that automated tests ran there. "Expected" means that nothing is
known to prevent it, but nobody ran it.

| | iOS | Android | macOS | Windows, Linux | Web |
|---|---|---|---|---|---|
| `headwater`, `_core`, `_entities`, `_sync` | Tested | Tested | Tested | Tested | Tested |
| `headwater_flutter` | Tested | Tested | Tested | Tested | Expected |
| `headwater_drift` | Tested | Tested | Tested | Tested | Tested |
| `headwater_realtime` | Tested | Tested | Tested | Tested | Tested, except server-sent events |
| `headwater_dio` | Expected | Expected | Tested | Tested | Tested |
| `headwater_protocol` | Expected | Expected | Tested | Tested | Expected, without hints |
| `headwater_testing`, `_devtools`, `_tracelens` | Expected | Expected | Tested | Tested | Tested |
| `headwater_server`, `_conformance` | | | Tested | Tested | |

- Android was an emulator and one phone, a Samsung Galaxy S21 Ultra with Android 15.
  iOS was only simulators. Both ran debug builds.
- On Windows, `headwater_server` and `headwater_conformance` were tested without
  PostgreSQL, so the full run of the conformance checks was only on macOS and Linux.
- The web was Chrome, compiled to JavaScript.
- In a browser, a page is not told why a request failed. A write that could not
  connect may therefore have arrived, and is treated like that.
- In a browser, Dio cannot read a stream, so `HeadwaterServer.follow` does
  nothing there. The engine still reads changes at the times in its `SyncPolicy`.
- Saving on disk in a browser needs `sqlite3.wasm` and a worker, as
  [Drift explains](https://drift.simonbinder.eu/platforms/web/).

## Maturity

Every package is a preview. The API can still change.

| Packages | State |
|---|---|
| `headwater`, `_core`, `_flutter`, `_entities`, `_drift`, `_dio`, `_testing` | Preview. Covered by tests, including races and restarts |
| `headwater_realtime`, `_sync`, `_protocol`, `_server`, `_conformance`, `_devtools`, `_tracelens`, and `headwater-server` | Experimental. Also covered by tests, but not proven with a real backend over a long time |

## Versions

- The packages have separate versions. Each says which versions of the others it
  works with, so `dart pub upgrade` picks a set that fits.
- Before 1.0.0, a change that breaks code raises the second number, as `^0.1.0`
  expects. Its changelog says what to change.
- These additions do not count as breaking: a new value of `DataEventKind`
  or `DataCause`, a new fact in an `Inspection`, and a new optional
  parameter. Give a `switch` over these two a default case.
- The text of `toString` and of messages can change at any time.

## What an upgrade does to saved data

| Data | If its format changes |
|---|---|
| Cache in `DriftCacheStore` | It is dropped and loaded again |
| Your own tables, with `DriftRecords` | They are never touched |
| Records and unsent writes in `DriftSyncStore` | They are kept. An older package refuses to open tables of a newer one, and changes nothing |
| Tables of the servers | `createTables` adds what is missing and changes no data. There is one format |

Your own formats are up to you:

- A cached value whose shape changed: raise `version` in its `JsonValueCodec`.
  Add `upgrade` to convert old values. Without it they are loaded again.
- The input of an offline write: raise `version` in its `SyncOperation` and add
  `upgrade`, because unsent writes of an old app must still work. Let the server
  accept the old versions for as long as someone may have an old app.
- What a feed contains: raise `version` in its `SyncFeed`. The device then reads
  it again from the start.

Before you ship an update, install the old app, make a write without a
connection, install the new one over it, and see that the write arrives.

## Apps and servers

Version 1 of the [protocol](protocol/v1) does not change in a way that breaks an
old app or an old server. New fields are optional, and both sides ignore fields
that they do not know. The version is in the address, so a server can offer
several.

You can replace the Node.js server with the Dart server and back. They use the
same tables, and can run at the same time.
