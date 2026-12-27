# headwater_protocol

Connects [headwater_sync](https://pub.dev/packages/headwater_sync) to a server
without writing the requests yourself. The server follows a small, open
[protocol](https://github.com/mixin27/headwater/tree/main/protocol/v1). There are packages for
[Dart](https://github.com/mixin27/headwater/tree/main/packages/headwater_server)
and [Node.js](https://github.com/mixin27/headwater/tree/main/server/node), and you
can implement it in any language.

```dart
import 'package:dio/dio.dart';
import 'package:headwater_protocol/headwater_protocol.dart';
import 'package:headwater_sync/headwater_sync.dart';

final server = HeadwaterServer(
  Dio(),
  'https://example.com/sync',
  headers: (scope) async => {
    'authorization': 'Bearer ${await tokens.of(scope.principal)}',
  },
);

final sync = SyncEngine(
  client,
  store: DriftSyncStore(database),
  backend: server.backend,
  collections: [products],
  operations: [sell],
  feeds: const [
    SyncFeed('shop', collections: {'products'}),
  ],
);

// Optional: read changes as soon as they happen.
final hints = server.follow(sync);
```

If you have an API already, you do not need this package. Give your own functions
to `SyncBackend`.

## What it does

- **Sends writes safely.** A sale whose answer got lost is sent again with the same
  ID, and the server does it once.
- **Trusts only the server.** A proxy, a login page or an error on the way never
  counts as an answer to a sale. The sale waits and goes again.
- **Sends many at once.** Up to 50 writes and 1 MiB go in one request.
- **Reads changes in pages**, and everything again if the device was away for too
  long.

## Who is signed in

`headers` gets the scope that the writes belong to. Return the credentials of that
user, not of whoever uses the app now. If the server answers that nobody is signed
in, nothing is sent until you call `client.revalidate()`.

## Changes at once

`follow` keeps a connection on which the server says that something changed. The
engine then reads it. If the connection breaks, it comes back after a random and
growing time. Meanwhile, the engine reads at the times in its `SyncPolicy`.

Call `hints.close()` when you do not need it any longer. In a browser, `follow`
does nothing.

## Good to know

- A server can refuse a write with a code, which is `OutboxEntry.failureCode`. The
  protocol has `forbidden`, `invalid_input`, `invalid_write`, `id_reused` and
  `unsupported_operation`. The last one means that the app is newer than the
  server, so update the server first.
- A write larger than 1 MiB is refused with `too_large`.
- `follow` is optional, and so is `capabilities`, which tells what a server offers.

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
