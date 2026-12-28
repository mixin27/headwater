# headwater

A data client for Dart and Flutter. It sits between your app and your API and
takes care of the parts that are easy to get wrong:

- **One request for many readers.** Reads of the same data share a request.
- **Fast screens.** Cached data shows at once while a refresh runs.
- **Failures keep your data.** A failed refresh does not blank the screen, and
  temporary problems are retried.
- **No late surprises.** A slow old response never overwrites newer data, and
  one user's data never appears for another.
- **Works after a restart.** Values can be saved on disk, in your own database
  if you like, and show at once without a connection.
- **Long lists.** Pages load as the user scrolls, and only some stay in memory.
- **Instant edits.** A change shows at once, and only that change is taken back if
  the server refuses it.
- **Live updates.** Changes from a server show as they happen. A lost message is
  noticed, and what it changed is loaded.
- **Offline work.** Writes made without a connection are saved, survive a crash,
  and reach the server once. Conflicts are settled by your rule or by a person.
- **No guessing.** DevTools shows why data was loaded and what waits to be sent.
- **Honest writes.** A write is confirmed, rejected or uncertain. One that may
  have worked is never sent twice behind your back.

It works with any function that returns a `Future`, and with any state
management. It needs no code generation.

**[Read the documentation](https://headwater.kyawzayartun.com/)**, or
[try the live demo](https://headwater.kyawzayartun.com/demo/) in your browser.

```dart
final client = DataClient();

final products = DataQuery<List<Product>>(
  key: QueryKey(['products', {'category': 'drinks'}]),
  fetcher: (context) => api.products(category: 'drinks'),
);

final list = await client.fetch(products);
client.watch(products).listen(render);
```

## Packages

| Package | Use it for |
|---|---|
| [headwater](packages/headwater) | Loading, caching, watching and changing data |
| [headwater_flutter](packages/headwater_flutter) | Widgets that build from cached and live data |
| [headwater_entities](packages/headwater_entities) | One version of a record on every screen |
| [headwater_realtime](packages/headwater_realtime) | Live updates over WebSocket, server-sent events or polling |
| [headwater_sync](packages/headwater_sync) | Writing without a connection, and settling conflicts |
| [headwater_protocol](packages/headwater_protocol) | Sending offline writes to a server with a ready-made protocol |
| [headwater_server](packages/headwater_server) | Receiving offline writes in a Dart server |
| [headwater_conformance](packages/headwater_conformance) | Testing a server in any language |
| [headwater_drift](packages/headwater_drift) | Saving data on disk with Drift |
| [headwater_dio](packages/headwater_dio) | HTTP with Dio, including cache headers and precise failures |
| [headwater_devtools](packages/headwater_devtools) | Seeing in DevTools, or in a log, what the client does |
| [headwater_tracelens](packages/headwater_tracelens) | Seeing reads and writes in TraceLens |
| [headwater_testing](packages/headwater_testing) | Testing code that uses headwater |
| [headwater_core](packages/headwater_core) | The shared types, for writing adapters |

All except `headwater_flutter` are pure Dart and work without Flutter.

Any backend works. If you want a ready-made one for offline writes, there are two
for PostgreSQL: [headwater_server](packages/headwater_server) for Dart and
[headwater-server](server/node) for Node.js. They follow an open
[protocol](protocol/v1) that you can
[implement in another language](protocol/v1/IMPLEMENTING.md).

## Try it

```bash
git clone https://github.com/mixin27/headwater.git
cd headwater
flutter pub get
dart run examples/cli_quickstart/bin/cli_quickstart.dart
```

There are four Flutter apps. [feed](examples/feed) is a long list with search,
paging and edits. [offline_catalog](examples/offline_catalog) keeps products in
the app's own database. Both work without a connection. [market](examples/market)
shows live prices, and lets you lose messages and break the connection.
[pos_register](examples/pos_register) has two shop tills that sell without a
connection, and lets you cut the power and lose answers:

```bash
cd examples/pos_register
flutter pub get
flutter run
```

The examples simulate their data source, so they need no server.

## What it runs on

Every package is a preview, and some are experimental.
[COMPATIBILITY.md](COMPATIBILITY.md) lists the platforms and versions, how far each
part is proven, and what an upgrade does to your code, saved data and servers.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). To report a vulnerability, see
[SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
