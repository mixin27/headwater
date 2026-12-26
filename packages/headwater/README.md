# headwater

A data client for Dart and Flutter that shares duplicate requests, serves
cached data while it refreshes, and keeps late responses from overwriting newer
data.

It works with any function that returns a `Future`. It needs no code generation,
database or particular state management.

## Quick start

```dart
import 'package:headwater/headwater.dart';

final client = DataClient();

final products = DataQuery<List<Product>>(
  key: QueryKey(['products', {'category': 'drinks', 'page': 1}]),
  fetcher: (context) => api.products(category: 'drinks', page: 1),
);

// Load once. Reads at the same time share one request.
final list = await client.fetch(products);

// Or follow every change.
final subscription = client.watch(products).listen((snapshot) {
  if (snapshot.isLoading) return showSpinner();
  if (snapshot.hasValue) showProducts(snapshot.valueOrNull!);
  if (snapshot.failure != null) showRetry();
});
```

## Operations

| Call | What it does |
|---|---|
| `fetch` | Returns a cached value if there is one, else loads it. A stale value is returned at once and refreshed in the background |
| `fetchOnce` | The same, without creating a `DataQuery` first |
| `start` | The same, and the read can be cancelled |
| `watch` | A stream with the current snapshot, then every change |
| `peek` | What is in memory now. Never starts a request |
| `refresh` | Waits for a current value from the source |
| `invalidate` | Marks values as out of date. Watched values reload now |
| `evict` | Removes values |
| `changeScope` | Switches user, tenant or access level |
| `close` | Stops all work |

`fetch` can return a stale value. After saving a change, use `refresh`, or
`invalidate` for data that is on screen.

## How long data is kept

```dart
const QueryPolicy(
  staleTime: Duration(seconds: 30),    // served without a refresh
  retentionTime: Duration(minutes: 5), // kept in memory when unused
  maxAge: Duration(hours: 24),         // never served at or past this age
);
```

These are the defaults. Set a policy on a query, or change the default in
`ClientConfig`. The client keeps at most 256 unused values and removes the least
recently used first.

## Signing in and out

```dart
await client.changeScope(DataScope(tenant: 'shop7', principal: user.id));
```

The switch is immediate. Waiting reads fail with `ScopeChangedFailure`, streams
end after an empty snapshot, and late responses for the old user are ignored.
The old user's values are removed unless you pass `purge: false`.

Load data with the credentials that match `context.scope`.

## Cancelling requests

`context.cancelSignal` triggers when nobody needs a result anymore. Connect it
to your HTTP client to stop the transfer. With Dio:

```dart
fetcher: (context) async {
  final token = CancelToken();
  context.cancelSignal.whenCancelled.then((_) => token.cancel());
  final response = await dio.get<List<dynamic>>(
    '/products',
    cancelToken: token,
  );
  return parseProducts(response.data!);
},
```

## Failures

Reads fail with a `DataFailure`. If your fetcher throws, you get a
`FetchFailure` whose `cause` is the original error. In a watched stream,
failures arrive in `snapshot.failure`, and the stream continues.

## Good to know

- Values are kept in memory only, and are lost when the app stops.
- Each client and each isolate has its own cache and requests.
- Failed requests are not retried automatically, and there is no built-in
  timeout. Set a timeout in your HTTP client.
- Queries with equal keys must have the same type. If Dart infers the type from
  a `Future<void>` return, write it out: `fetchOnce<Product>(...)`.
- Do not change a cached list or object. Every reader receives the same one.

## Platforms

Pure Dart, with no dependency on Flutter, `dart:io` or browser libraries. Tests
run on the Dart VM and in Node.js.
