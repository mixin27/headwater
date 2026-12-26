# headwater

A data client for Dart and Flutter. It sits between your app and your API and
takes care of the parts that are easy to get wrong:

- **One request for many readers.** Reads of the same data share a request.
- **Fast screens.** Cached data shows at once while a refresh runs.
- **Failures keep your data.** A failed refresh does not blank the screen.
- **No late surprises.** A slow old response never overwrites newer data, and
  one user's data never appears for another.

It works with any function that returns a `Future`, and with any state
management. There is no code generation.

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
| [headwater](packages/headwater) | Loading, sharing, caching and watching data |
| [headwater_core](packages/headwater_core) | The shared types, for writing adapters and tests |

Both are pure Dart and work without Flutter.

## Try it

```bash
git clone https://github.com/mixin27/headwater.git
cd headwater
dart pub get
dart run examples/cli_quickstart/bin/cli_quickstart.dart
```

The example simulates its data source, so it needs no server.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). To report a vulnerability, see
[SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
