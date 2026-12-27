# Benchmarks

```bash
cd benchmarks
dart run bin/pages.dart
dart run bin/records.dart
```

`pages.dart` scrolls through a SQLite table with 1,000,000 rows, 50 at a time,
and back. It fails if more than 10 pages stay in memory or if a page is not read
through the index.

`records.dart` changes one record at a time in a list of 100,000. It fails if a
change copies the list or reaches a row that did not change.

The tests run both with less data, and check the limits but not the times. Times
depend on your computer, so compare only runs on the same one.
