# headwater_tracelens

Shows the reads and writes of [headwater](https://pub.dev/packages/headwater) in
[TraceLens](https://pub.dev/packages/tracelens), next to the other work of your
app.

```yaml
dependencies:
  headwater_tracelens: ^0.1.0-dev.1
  tracelens: ^1.0.0
```

```dart
import 'package:headwater/headwater.dart';
import 'package:headwater_tracelens/headwater_tracelens.dart';
import 'package:tracelens/tracelens.dart';

final lens = TraceLens.local();
final client = DataClient(
  config: ClientConfig(observers: [TraceLensObserver(lens)]),
);

Future<int> openCart(DataQuery<int> cart) =>
    lens.trace('open-cart', () => client.fetch(cart));
```

| In TraceLens | Is |
|---|---|
| `headwater.read` | One request for data, from the moment it is needed until it ends |
| `headwater.write` | One write |
| `headwater.fetchSent`, `headwater.evicted` and others | Something that happened at one moment |

A read that another one needed is inside of it, and a read within `lens.trace`
belongs to that trace. If several callers share a request, it belongs to the
first one.

Each span says why the data was needed, how often it was tried and why it failed.
It never contains keys, scopes, values or error text. The name is the `label` of
your query. TraceLens accepts letters, digits, `_`, `.`, `:` and `-` in it, and
shows `invalid-label` for anything else.

Reads that were answered from memory are left out, because there can be
thousands. Use `TraceLensObserver(lens, cacheHits: true)` to see them.

TraceLens records nothing in release builds, and then this package does nothing.
For release builds, use `DataRecorder` from
[headwater_devtools](https://pub.dev/packages/headwater_devtools).

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
