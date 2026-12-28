---
title: Which packages do I need?
description: Start with one package, and add others for what they do.
---

Start with one:

- **Flutter app:** [headwater_flutter](/packages/headwater_flutter/). It includes
  `headwater` and `headwater_realtime`.
- **Dart without Flutter:** [headwater](/packages/headwater/).

Then add what you need. Nothing else is required.

| I want to | Add | Guide |
|---|---|---|
| Load over HTTP with Dio | [headwater_dio](/packages/headwater_dio/) | [Reading and caching](/guides/reading/#over-http) |
| Show data after a restart | [headwater_drift](/packages/headwater_drift/) | [Saving on disk](/guides/disk/) |
| Show the same record on several screens | [headwater_entities](/packages/headwater_entities/) | [Long lists and shared records](/guides/lists/#shared-records) |
| Show changes as they happen | [headwater_realtime](/packages/headwater_realtime/) | [Live updates](/guides/live/) |
| Accept writes without a connection | [headwater_sync](/packages/headwater_sync/) and `headwater_drift` | [Selling offline](/guides/offline/) |
| See why data was loaded | [headwater_devtools](/packages/headwater_devtools/) | [Finding problems](/guides/devtools/) |
| See reads and writes in TraceLens | [headwater_tracelens](/packages/headwater_tracelens/) | |
| Test my code | [headwater_testing](/packages/headwater_testing/) | [Testing](/guides/testing/) |

## For offline writes, a server

Offline writes need a server that does each write once. Choose what fits:

| My server is | Use |
|---|---|
| New, in Dart | [headwater_server](/packages/headwater_server/), and [headwater_protocol](/packages/headwater_protocol/) in the app |
| New, in Node.js | [headwater-server](/packages/headwater-server/) from npm, and `headwater_protocol` in the app |
| New, in another language | The [protocol](/reference/protocol/), tested with [headwater_conformance](/packages/headwater_conformance/), and `headwater_protocol` in the app |
| My own API | Your functions in a `SyncBackend`. See [what your server has to do](/packages/headwater_sync/#what-your-server-has-to-do) |

## You do not need headwater if

- your app loads something once and never again. A `Future` is enough.
- all data is on the device and never leaves it. A database is enough.

## For adapters

[headwater_core](/packages/headwater_core/) has the types that the others share.
Depend on it to connect another HTTP client or another database.
