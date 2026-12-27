# headwater_flutter

Flutter widgets for [headwater](https://pub.dev/packages/headwater), which this
package re-exports.

```dart
import 'package:headwater_flutter/headwater_flutter.dart';

void main() => runApp(
  DataClientScope(create: DataClient.new, child: const MyApp()),
);

final products = DataQuery<List<Product>>(
  key: QueryKey(['products']),
  fetcher: (context) => api.products(),
);

class ProductsView extends StatelessWidget {
  const ProductsView({super.key});

  @override
  Widget build(BuildContext context) => QueryBuilder(
    query: products,
    builder: (context, snapshot) {
      if (snapshot.isLoading) return const LoadingView();
      final items = snapshot.valueOrNull;
      if (items == null) return const ErrorView();
      return ProductList(items, isOutdated: snapshot.failure != null);
    },
  );
}
```

## Widgets

| Widget | Purpose |
|---|---|
| `DataClientScope` | Provides a client. `DataClientScope.of(context)` returns it |
| `QueryBuilder` | Builds from the snapshot of a query |
| `QuerySelector` | Rebuilds only when a selected part of it changes |
| `LiveBuilder` | Builds from the state of a live topic |
| `LiveSelector` | Rebuilds only when a selected part of it changes |
| `PagedBuilder` | Opens an `InfiniteDataQuery` and builds from what is loaded |
| `PagedListView` | A list that loads more near its ends and keeps its place |

`DataClientScope(create: ...)` closes the client for you. If the client has a
store, use `DataClientScope.value` and close the client, then the database,
yourself.

## Long lists

```dart
PagedBuilder(
  query: articles, // an InfiniteDataQuery
  builder: (context, snapshot, pager) {
    if (snapshot.isLoading) return const LoadingView();
    if (!snapshot.hasValue) return RetryView(onRetry: pager.loadNext);
    return PagedListView(
      pager: pager,
      snapshot: snapshot,
      itemBuilder: _buildRow,
      edgeBuilder: (context, edge, {required isStart}) =>
          edge.status == PageEdgeStatus.failed
          ? RetryView(onRetry: isStart ? pager.loadPrevious : pager.loadNext)
          : const SizedBox(height: 48),
    );
  },
);
```

- The query keeps up to `maxPages` pages in memory. Make sure that they fill at
  least four screens.
- Visible items do not move when pages before them are added or removed.
- Pass a method such as `_buildRow` as `itemBuilder`, not a closure, and only the
  rows that changed are built again. The method must depend only on its item and
  the context.
- The scroll position counts from an item in the middle, so do not save it.

## Live data

```dart
LiveSelector(
  topic: prices, // a LiveView<Map<String, int>, ...>
  select: (state) => state.valueOrNull?[product.id],
  builder: (context, price) => PriceTag(price),
);
```

Many rows can follow one topic. They share its connection, and a row rebuilds
only when its own part changes. See
[headwater_realtime](https://pub.dev/packages/headwater_realtime) for topics.

`DataClientScope.liveOf(context)` returns the hub. If you create a hub yourself,
pass it as `DataClientScope.value(live: ...)`, so that both use the same
connections.

## What they take care of

- The first frame already shows cached data.
- Rebuilding does not load again. Only a new key does, so put everything that
  changes the result in the key.
- A widget that is off screen, or in an app that is hidden, pauses: it stops
  polling and rebuilding. Live topics go on, and the widget returns with the
  newest value.
- When the app returns, data on screen that is out of date reloads. Turn this off
  with `revalidateOnResume: false`.
- After `changeScope`, no frame shows the old user's data.

When the connection returns, call `DataClientScope.of(context).revalidate()`,
for example from a connectivity package.

## Other state management

`client.watch(query)` is a normal stream. Use it in a Bloc, a Riverpod
`StreamProvider` or a `StreamBuilder`, and use these widgets only where they
help.

## Platforms

Tested on iOS, Android and macOS. It has no platform code, so it should work
wherever Flutter does. See
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
