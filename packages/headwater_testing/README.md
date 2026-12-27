# headwater_testing

Test helpers for code that uses
[headwater](https://pub.dev/packages/headwater). Add it to `dev_dependencies`.

```dart
import 'package:headwater/headwater.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

void main() {
  test('refreshes after 30 seconds', () async {
    final clock = FakeClock();
    final source = FakeSource<String>();
    final client = DataClient(config: ClientConfig(clock: clock));
    final query = DataQuery(key: QueryKey(['a']), fetcher: source.fetch);

    final read = client.fetch(query);
    await settle();
    await source.succeed(0, 'first');
    expect(await read, 'first');

    clock.advance(const Duration(seconds: 30));
    await client.fetch(query);
    await settle();
    expect(source.calls, hasLength(2));
    await client.close();
  });
}
```

| Helper | Purpose |
|---|---|
| `FakeSource` | A data source whose calls stay open until you finish them |
| `FakeLiveSource` | A live source that sends only what you tell it to |
| `FakeClock` | A clock that moves only when you say so |
| `settle` | Runs queued asynchronous work without real waiting |
| `MemoryCacheStore` | A store that survives a simulated restart, and can fail or hang |
| `MemorySyncStore` | The same for unsent writes |
| `RecordingObserver` | Keeps the diagnostic events of a client |

## Testing an adapter

`package:headwater_testing/http_contract.dart` has a suite for adapters that
connect headwater to an HTTP client. It checks validators, cache headers,
failures, cancellation and writes against a local server.

```dart
void main() => testHttpAdapter(read: readWithMyClient, write: writeWithMyClient);
```

`package:headwater_testing/store_contract.dart` has one for `CacheStore`
implementations. It checks scopes, keys, tags and expiry.

```dart
void main() => testCacheStore(() => MyStore());
```

`package:headwater_testing/sync_store_contract.dart` has one for
`DurableSyncStore` implementations. It checks transactions, scopes, and which
writes may be sent.

```dart
void main() => testSyncStore(() => MySyncStore());
```

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
