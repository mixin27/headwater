# Benchmarks

```bash
cd benchmarks
dart run bin/pages.dart
dart run bin/records.dart
dart run bin/live.dart
dart run bin/outbox.dart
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

The tests run them with less data, and check the limits but not the times. Times
depend on your computer, so compare only runs on the same one.
