## 0.1.0-dev.1

- Add scopes, query keys, snapshots, typed failures, cancellation, clocks and
  diagnostic events.
- Add the request types that adapters use, including caching information.
- Add `ValueCodec`, `JsonValueCodec`, `CacheStore` and `RecordOwner` for saving
  data on disk.
- Add `EntityHost`, `LocalEdit` and `EditStack` for shared records and edits.
- Add `LiveSource`, `LiveEvent` and `LiveReady` for servers that send changes.
- Add `DurableSyncStore` for saving records and unsent writes.
- Add `Inspectable` for parts that say what they hold.
- Add `FakeClock` in `package:headwater_core/testing.dart`.
