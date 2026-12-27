# Benchmarks

```bash
cd benchmarks
dart run bin/pages.dart
dart run bin/records.dart
dart run bin/live.dart
dart run bin/outbox.dart
dart run bin/reads.dart
dart run bin/policies.dart
```

`pages.dart` scrolls through a SQLite table with 1,000,000 rows, 50 at a time,
and back. It fails if more than 10 pages stay in memory or if a page is not read
through the index.

`records.dart` changes one record at a time in a list of 100,000. It fails if a
change copies the list or reaches a row that did not change.

`live.dart` follows a market for 10 minutes at 1,000 trades a second and then for
10 seconds at 10,000, while one message in 2,000 gets lost. Each trade is two
events. Time is simulated here, so it takes only as long as the work does. A
second part sends 10,000 trades a second in real time. It fails if a sum was
wrong at any moment, if a price is wrong in the end or if too many events wait.

`outbox.dart` saves 10,000 edits of 100 records in a SQLite file without a
connection, and then sends them. One answer in ten gets lost, and the app stops
five times without warning. It fails if an edit is lost or done twice, or if
edits of one device are a conflict with each other.

`reads.dart` reads 1 KiB values from memory and from a SQLite file, with and
without a recording, and compares that with a plain map. It fails if 1,000
readers cause more than one request, if 95% of the reads are not within 5 ms from
memory and 50 ms from disk, or if something is left after 60,000 listeners.

`policies.dart` replays the same reads with and without
`EvictionPolicy.leastUsed` and `ClientConfig.adaptsToServer`. It fails if they do
not help where they should, or if they keep more in memory. The time for the busy
server is simulated.

The tests run them with less data, and check the limits but not the times. Times
depend on your computer, so compare only runs on the same one.

Scrolling is measured in profile builds of two examples, on a computer or a real
phone. [market](../examples/market) scrolls through 500 prices, without trades
and with 1,000 a second. [feed](../examples/feed) scrolls through pages that load
and are saved:

```bash
cd examples/market # or examples/feed
flutter drive --profile -d macos --driver=test_driver/integration_test.dart --target=integration_test/scroll_profile.dart
```

It fails if 1% of the frames or more take longer than the screen allows. Keep the
window visible, because hidden windows do not draw.
