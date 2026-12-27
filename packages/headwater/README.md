# headwater

A data client for Dart and Flutter. It shares and retries requests, serves
cached data while it refreshes, keeps late responses from overwriting newer
data, and reports honestly how each write ended.

It works with any function that returns a `Future`. It needs no code generation,
database or particular state management. For widgets, see
[headwater_flutter](https://pub.dev/packages/headwater_flutter).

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

For HTTP, [headwater_dio](https://pub.dev/packages/headwater_dio) handles
cancellation, cache headers and failures for you.

## Reading

| Call | What it does |
|---|---|
| `fetch` | Returns a value, from the cache or the network |
| `fetchOnce` | The same, without creating a `DataQuery` first |
| `start` | The same, and the read can be cancelled |
| `watch` | A stream with the current snapshot, then every change |
| `watchDependent` | Watches a query that needs another query's value |
| `peek` | What is in memory now. Never starts a request |
| `refresh` | Waits for a current value from the source |
| `prefetch` | Loads data early, after more important work |

### Read modes

The mode decides how a read uses the cache. Set it in a policy, or for one read:
`client.fetch(products, mode: ReadMode.networkFirst)`.

| Mode | Fresh value | Stale value | No usable value |
|---|---|---|---|
| `staleWhileRevalidate` (default) | Returned | Returned, then refreshed | Waits |
| `cacheFirst` | Returned | Waits | Waits |
| `networkFirst` | Waits. Used if offline | Waits. Used if offline | Waits |
| `networkOnly` | Waits | Waits | Waits |
| `cacheAndNetwork` | Returned, then refreshed | Returned, then refreshed | Waits |
| `cacheOnly` | Returned | Returned | Fails |
| `noStore` | Waits. Nothing is shared or kept | Same | Same |

With the default mode, `fetch` can return a stale value. After saving a change,
use `refresh`, or watch the data.

### How long data is kept

```dart
const QueryPolicy(
  staleTime: Duration(seconds: 30),    // served without a refresh
  retentionTime: Duration(minutes: 5), // kept in memory when unused
  maxAge: Duration(hours: 24),         // never served at or past this age
  timeout: Duration(seconds: 30),      // includes waiting and retries
  retry: RetryPolicy(maxAttempts: 3),
);
```

These are the defaults. Set a policy on a query, or change the default in
`ClientConfig`. The client keeps at most 256 unused values.

### Keeping data current

```dart
client.invalidate(QueryKey(['products']), exact: false); // by key prefix
client.invalidateTags({'products'});                     // by tag
client.evict(QueryKey(['products', 7]));                 // remove it
client.watch(orders, pollInterval: const Duration(seconds: 10));
client.revalidate(); // when the app resumes or the connection returns
```

Watched data reloads right away. Other data reloads when next read. Pausing a
stream subscription also pauses its polling.

### Saving data on disk

Give the client a store and the query a codec. After a restart the saved value
shows at once, with or without a connection, and then refreshes as usual.

```dart
final client = DataClient(
  config: ClientConfig(store: DriftCacheStore(database)),
);

final products = DataQuery<List<Product>>(
  key: QueryKey(['products']),
  fetcher: (context) => api.products(),
  codec: JsonValueCodec(
    schema: 'products',
    toJson: (products) => [for (final p in products) p.toJson()],
    fromJson: (json) => [
      for (final p in json! as List<Object?>) Product.fromJson(p),
    ],
  ),
);
```

[headwater_drift](https://pub.dev/packages/headwater_drift) has the store. It can
also keep values in your app's own tables, with the `owner` of a query.

- Values that cannot be read, for example after the format changed, are loaded
  again. Raise the codec's `version` when you change the format, and pass
  `upgrade` to keep old values.
- If the disk fails or is slow, reads use the network instead.
- `maxAge` counts the time the app was closed.
- Data on disk is not encrypted. Use an encrypted database if you need that.
- Close the client first, then the store's database.

### Loading long lists

```dart
final articles = InfiniteDataQuery<Article, String>(
  key: QueryKey(['articles', search]),
  fetchPage: (context, cursor) async {
    final page = await api.articles(search, after: cursor);
    return DataPage(items: page.articles, next: page.nextCursor);
  },
  idOf: (article) => article.id,
);

final pager = client.openPages(articles);
pager.stream.listen((snapshot) => render(snapshot.items));
pager.loadNext();
```

- At most `maxPages` pages stay in memory, 10 unless you change it. `loadNext`
  and `loadPrevious` move this window.
- An item that is on two pages is shown once.
- If a page changes where it ends, the pages after it load again from there, so
  nothing is missing in between.
- `snapshot.next` and `snapshot.previous` say whether there is more, and whether
  loading it failed.
- Close the pager when the list is gone. For widgets, use `PagedListView` from
  [headwater_flutter](https://pub.dev/packages/headwater_flutter).

### Loading many items at once

```dart
final prices = QueryBatch<String, Price>(
  load: (context, ids) async => {
    for (final price in await api.prices(ids)) price.id: BatchItem.value(price),
  },
);

client.watch(prices.query(QueryKey(['price', id]), id));
```

Items needed within 10 ms share a request. Each is cached on its own, and one
failed item does not affect the others.

## Writing

```dart
final sell = DataMutation<Sale, Receipt>(
  send: (sale, context) => api.sell(sale, id: context.operationId),
  invalidatesTags: {'stock'},
);

switch (await client.mutate(sell, sale).outcome) {
  case MutationConfirmed(:final value):
    showReceipt(value);
  case MutationRejected(:final failure):
    showError(failure); // it had no effect
  case MutationUncertain():
    askToCheck(); // it may have worked
  case MutationCancelled():
    break;
}
```

`MutationUncertain` means the request was sent but no clear answer came back.
Such a write is not sent again unless you set `safeToRepeat: true`. Do that only
if your server stores the operation ID with the change and ignores repeats.

Set `lane` to send changes to the same item one at a time, in order.

### Showing a change at once

```dart
final rename = DataMutation<String, Shop>(
  send: (name, context) => api.renameShop(name),
  edits: (name) => [QueryEdit(shop, (shop) => shop.copyWith(name: name))],
  results: (answer, name) => [QueryEdit(shop, (_) => answer)],
);
```

`edits` show right away, and `snapshot.pendingWrites` counts them. Then:

| The write is | The change |
|---|---|
| Confirmed | Stays. `results` replace it with the server's answer. Without them, the query loads again |
| Rejected or cancelled | Is taken back. Later changes stay |
| Uncertain | Stays until the next load shows what happened |

A change can be applied again to newer data, so set a value instead of adding to
it.

If the same item is in several queries,
[headwater_entities](https://pub.dev/packages/headwater_entities) changes it in
all of them.

Writes are kept in memory only. If the app stops, unsent writes are lost.

## Failures

Reads fail with a `DataFailure`. In a watched stream, failures arrive in
`snapshot.failure`, and the stream continues.

Throw one of these in your own functions, so that headwater knows what to do:

| Failure | Retried | A write may have worked |
|---|---|---|
| `TransportFailure`, offline | Yes | No |
| `TransportFailure`, rate limited | Yes, after the wait the server asked for | No |
| `TransportFailure`, timeout or interrupted | Yes | Yes |
| `TransportFailure`, server | With 502, 503, 504 or no status | Yes |
| `AccessFailure` | After signing in again | No |
| `RejectedFailure` | No | No |
| `DataFormatFailure` | No | Yes |

Anything else becomes a `FetchFailure`, which is not retried.

## Signing in and out

```dart
final client = DataClient(
  scope: DataScope(tenant: 'shop7', principal: user.id),
  config: ClientConfig(onUnauthenticated: (scope) => auth.refreshToken()),
);

await client.changeScope(DataScope(tenant: 'shop7', principal: other.id));
```

`onUnauthenticated` runs once, however many requests were denied. If it returns
`true`, they are sent again.

`changeScope` is immediate. Waiting reads fail with `ScopeChangedFailure`,
streams end after an empty snapshot, and late responses for the old user are
ignored. Unsent writes are rejected, and writes on their way become uncertain.
The old user's values are removed from memory and disk unless you pass
`purge: false`. Await it to be sure that the disk is done.

Load data with the credentials that match `context.scope`.

## Limits

The client runs 6 reads at once, at most 2 of them prefetches or background
refreshes, and 4 writes. Data on screen goes first, and waiting work rises in
priority over time. Give queries a `group`, such as the host name, to run at
most 4 at once for each. All of this can be changed in `ClientConfig`.

Two settings are off by default, because they do not fit every app:

- `adaptsToServer: true` sends less while a server answers that there are too
  many requests, and more again when it works.
- `eviction: EvictionPolicy.leastUsed` keeps popular values when someone scrolls
  through many others.

`client.releaseMemory()` removes all values from memory that nobody uses.

## Seeing what happens

Give queries a `label`, and add an observer:

```dart
final class Log implements DataObserver {
  @override
  void onEvent(DataEvent event) => print(event);
}

final client = DataClient(config: ClientConfig(observers: [Log()]));
```

Events say why a request was needed, how long it waited, how often it was tried
and why it failed. They never contain keys, scopes, values or error text.
`client.inspect()` describes what is in memory in the same way.
[headwater_devtools](https://pub.dev/packages/headwater_devtools) shows all of it
in DevTools.

## Cancelling requests

`context.cancelSignal` triggers when nobody needs a result anymore, or when time
runs out. Connect it to your HTTP client to stop the transfer. If you do not,
the late result is still ignored.

## Good to know

- Values without a `codec` or `owner`, and all writes, are kept in memory only.
  They are lost when the app stops.
- Each client and each isolate has its own cache, requests and limits. Use one
  client for each store.
- Queries with equal keys must have the same type. If Dart infers the type from
  a `Future<void>` return, write it out: `fetchOnce<Product>(...)`.
- Do not change a cached list or object. Every reader receives the same one.
- A fetcher may read other queries through the client. Queries that wait for
  each other fail with a `ConfigurationFailure`.

## Platforms

Pure Dart, with no dependency on Flutter, `dart:io` or browser libraries. Tests
run on the Dart VM, in Node.js and in Chrome.
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md) says what is tested where,
and what an upgrade does to your code and data.
