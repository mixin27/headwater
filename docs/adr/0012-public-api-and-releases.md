# 12. Public API and releases

Date: 2026-12-27. Status: accepted, except the versions, which are for the maintainer.

## Context

14 Dart packages and one for npm are ready to be tried by others. Until now nothing
showed whether a change breaks someone, and nothing had run on Android or in a browser.

## Decisions

1. **The API is a file.** `tool/api.dart` writes the public API of each package to
   `docs/api`, and `tool/check.dart` fails if it is different. It also fails if a type in
   the API is exported by no library, because then nobody can name it.
2. **What only our code calls is not public.** The review found `RecordChanges.save`,
   which would have stored the changes of an operation twice, and
   `HeadwaterServer.request` and `refusalOf`. They are functions in `src` now.
   `EditStack` is in `headwater_core`, but not in `headwater`.
3. **Interfaces that others implement stay small and explicit.** `CacheStore`,
   `DurableSyncStore`, `EntityHost`, `LiveSource`, `SyncStore` and `DataObserver` can be
   implemented, so a new member breaks people. Everything else is `final`, `sealed` or
   `base`, except the widgets and `SyncSession`.
4. **Tests in a real browser are a suite of their own,** `browser`, because they need
   Chrome. CI runs it. SQLite for the web comes from the Drift package, so nothing is
   downloaded.
5. **Maturity is said per package,** in `COMPATIBILITY.md`. "Tested" there means that
   automated tests ran on that platform. Experimental means not proven with a real
   backend over a long time.
6. **Versions stay `0.1.0-dev.1`, and nothing is published.** `docs/releasing.md` has a
   proposal and the steps. `tool/release.dart` tries them on a copy.

## Consequences

- The server and client packages both have a `StoredRecord`, `RecordChange`,
  `RecordEdit` and `RecordEditKind`. A program that uses both needs a prefix. The
  names fit both sides, so they stay.
- `docs/api` depends on how the analyzer prints declarations, so an upgrade of
  `analyzer` can change it without a change of the API.
