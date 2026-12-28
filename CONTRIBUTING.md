# Contributing to headwater

Bug reports from real apps, design discussion and code are all welcome. For a
larger change, open an issue first.

## Set up

This is a [Dart pub workspace](https://dart.dev/tools/pub/workspaces). You need
the Flutter SDK, which includes Dart, because one package has widgets.

```bash
git clone https://github.com/mixin27/headwater.git
cd headwater
flutter pub get
```

## Before you open a pull request

```bash
dart run tool/check.dart
```

This runs the checks that CI runs on the current SDK, except those in Chrome and
the documentation site. If you have Chrome, add the first with `--suite browser`. Use `--suite <name>` for one
of them, and `--help` for the list. The `web` and `protocol` suites need Node.js
22.18 or later.

The tests of the server with PostgreSQL run only if you name a server. Each one
uses a database of its own and removes it. This starts a database for them:

```bash
docker run --rm --detach --publish 127.0.0.1:5433:5432 --env POSTGRES_PASSWORD=test postgres:18-alpine
```

```bash
HEADWATER_TEST_DATABASE=postgres://postgres:test@127.0.0.1:5433/postgres dart run tool/check.dart --suite protocol
```

- Add tests for the behavior you change. Use `FakeClock` and futures the test
  controls. Do not wait for real time.
- Fix a race by first writing a test that fails because of it.
- Document public API, including how it fails. `docs/api` lists the API of each
  package. If you change it on purpose, run `dart run tool/api.dart` and commit the
  result.
- Use [Conventional Commits](https://www.conventionalcommits.org/) for titles,
  such as `fix(headwater): keep waiting reads after invalidate`.

## The protocol and the server

`protocol/v1` describes how devices and a server talk. `server/node` and
`headwater_server` are the servers, and `headwater_protocol` the client. All are
tested with the fixtures in `protocol/v1/fixtures`. `headwater_conformance` tests
the servers from outside, as it does with a server in any language.

- Version 1 does not change in a way that breaks an old device or server. New
  fields must be optional. Anything else needs a new version.
- To change the behavior, change the fixture first, and see all sides fail. Then run
  `dart run tool/fixtures.dart`, which copies them into `headwater_conformance`.
- Both servers use the same tables. Change them together, also the way they compute
  a digest or a cursor.

## The documentation site

`site` holds the guides. Its package pages are copies of the READMEs, so change the
READMEs. [site/README.md](site/README.md) says how to run it. Check a change with
`dart run tool/check.dart --suite site`, which needs Node.js 22.23 or later.

## The DevTools extension

The app in `devtools_extension` becomes a part of `headwater_devtools`. Its
compiled form is not in git. Build it to see your changes in DevTools, and before
you publish the package:

```bash
cd devtools_extension
dart run devtools_extensions build_and_copy --source=. --dest=../packages/headwater_devtools/extension/devtools
```

Then look at a program that goes on until you stop it. It prints the address of
DevTools:

```bash
cd packages/headwater_devtools
dart run --observe example/headwater_devtools_example.dart --watch
```

## Ground rules

1. **Data safety first.** Late results must never replace newer data, and one
   scope must never see another's.
2. **Diagnostics stay private.** Never put keys, scopes, values or error text in
   an event or a `toString`.
3. **Saved data is replaceable or untouched.** Anything in the cache may be
   dropped. Never delete or migrate an app's own tables.
4. **Packages stay independent.** Pure Dart packages must not import Flutter or
   `dart:io`. Do not import another package's `src/` files.
5. **Public text describes the present.** READMEs, changelogs, pubspec
   descriptions, API docs and examples say what the package does now. Plans
   belong in `docs/`.
6. **Scaffold with the official tools:** `dart create` for pure Dart,
   `flutter create` for Flutter.

Significant decisions are recorded in [docs/adr](docs/adr).

## Code of conduct

This project follows the [Contributor Covenant](CODE_OF_CONDUCT.md).
