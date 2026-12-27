# headwater_core

The shared types behind [headwater](https://pub.dev/packages/headwater). Most
apps should use `headwater`, which includes everything here.

Depend on this package directly to write an adapter.

| Type | Purpose |
|---|---|
| `DataScope` | Whose data is being read |
| `QueryKey` | A key compared by content, stable on every platform |
| `DataSnapshot` | A value with its age, activity and last failure |
| `DataFailure` | Typed failures that are safe to log |
| `CancelSignal` | Tells work that its result is no longer needed |
| `QueryContext`, `MutationContext` | What a request knows about itself |
| `FetchResult`, `ResponseInfo` | A loaded or confirmed value, and how it may be cached |
| `ValueCodec`, `CacheStore` | How values are saved on disk |
| `RecordOwner` | Connects a query to an app's own records |
| `EntityHost`, `LocalEdit`, `EditStack` | Shared records, and changes that can be taken back |
| `Clock` | A replaceable source of time |
| `DataObserver` | Receives diagnostic events without private data |

```dart
final a = QueryKey(['products', {'category': 'drinks', 'page': 2}]);
final b = QueryKey(['products', {'page': 2, 'category': 'drinks'}]);
print(a == b); // true
```

## Testing with a fake clock

```dart
import 'package:headwater_core/testing.dart';

final clock = FakeClock();
clock.schedule(const Duration(minutes: 1), refresh);
clock.advance(const Duration(minutes: 1)); // runs refresh now
```

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
