# headwater_entities

Shared records for [headwater](https://pub.dev/packages/headwater). Without it,
each query keeps its own copy of what it loaded. With it, a product that is in
two lists and on a detail screen is one record, so all three always agree.

```dart
import 'package:headwater/headwater.dart';
import 'package:headwater_entities/headwater_entities.dart';

final products = EntityType<Product>(
  'product',
  id: (product) => product.id,
  revision: (product) => product.version,
);

final records = EntityStore();
final client = DataClient(config: ClientConfig(entities: records));

final drinks = DataQuery<List<Product>>(
  key: QueryKey(['products', 'drinks']),
  fetcher: (context) => api.drinks(),
  entities: products.list,
);

final cola = DataQuery<Product>(
  key: QueryKey(['product', 7]),
  fetcher: (context) => api.product(7),
  entities: products.one,
);
```

Give a value of another shape an `inside`:

```dart
entities: products.list.inside(
  (page) => page.products,
  (page, products) => page.copyWith(products: products),
),
```

## Which version is shown

With a `revision`, the highest one wins, whatever order responses arrive in. A
removed record stays removed until a higher revision arrives. Use a version or
an update time from your server, never the device's clock.

Without a `revision`, the response to the request that started last wins. If a
record changed on the device while a request was on its way, nobody can tell
which one is newer. The change stays and the query loads once more.

If a list returns less than the detail request, `merge` keeps the rest:

```dart
merge: (current, newer) =>
    newer.copyWith(description: newer.description ?? current.description),
```

## Records inside records

```dart
final articles = EntityType<Article>(
  'article',
  id: (article) => article.id,
  parts: [
    EntityPart.of(
      authors.one,
      get: (article) => article.author,
      set: (article, author) => article.copyWith(author: author),
    ),
  ],
);
```

When an author changes, every article by that author does too.

## Changing records at once

```dart
final rename = DataMutation<Rename, Product>(
  send: (input, context) => api.rename(input.id, input.name),
  lane: (input) => 'product ${input.id}',
  edits: (input) => [
    products.patch(input.id, (p) => p.copyWith(name: input.name)),
  ],
  results: (product, input) => [products.put(product)],
);
```

`edits` show immediately. If the server refuses the write, only that change is
taken back, and later ones stay. `results` replace the edits with what the server
answered.

## Following records

```dart
records.watch(products, 7);  // one product, or null
records.get(products, 7);    // what is in memory now

final byShelf = EntityIndex(products, (Product product) => product.shelf);
records.watchIndex(byShelf, 'A1'); // loaded products on this shelf
```

An index knows only the records that are loaded. It does not replace a query.

Apply changes that arrive in another way, such as a push message, with `commit`.
All of them show together:

```dart
records.commit([products.put(changed), products.remove(9, revision: 14)]);
```

`commit` returns `false` if a patch had no record to change.

## Good to know

- A record stays in memory only while a query, a listener or a write needs it.
- Create one store for each client. The client closes it, and `changeScope`
  removes the old user's records.
- Do not modify records. Return changed copies.
- `id`, `revision`, `merge`, `get`, `set` and patches must not have side effects.
- Records that the server no longer returns leave the list, but other queries
  keep them until they load again. Use `remove` when you know one is deleted.

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
