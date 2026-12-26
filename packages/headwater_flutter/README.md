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

`DataClientScope(create: ...)` closes the client for you. If the client has a
store, use `DataClientScope.value` and close the client, then the database,
yourself.

## What they take care of

- The first frame already shows cached data.
- Rebuilding does not load again. Only a new key does, so put everything that
  changes the result in the key.
- A widget that is off screen, or in an app that is hidden, pauses: it stops
  polling and rebuilding.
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

Tested on iOS and macOS. It has no platform code, so it should work wherever
Flutter does.
