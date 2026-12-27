# ADR 11: The Dart server and the conformance runner

Status: accepted, 2026-12-27.

## Dart server

- `headwater_server` is for `shelf`, which most Dart servers use or can call. It has
  the same parts as `headwater-server` for Node.js, with the same names where the
  language allows it.
- Same tables, digest and cursor as in Node.js. So a team can move from one to the
  other, or run both, without a migration and without devices that read everything
  again. The price: numbers in a digest have to look like in JavaScript, and both
  servers must change together. `shared_database_test.dart` guards this.
- Transactions are done with `BEGIN` and `COMMIT` by hand, because `runTx` of
  `postgres` does not say whether an error came from the commit. Only an error with
  the severity `ERROR` means that nothing was saved. The Node.js server also took
  `FATAL` for that, which is wrong if the server ends during the commit. Fixed there
  too.
- `PostgresStore` takes a pool and `connect`. A pool of `postgres` cannot listen to
  channels, and a connection for listening must not go through a pooler anyway.
- `middleware` exists because `Cascade` of shelf goes on after a 404, and
  `cursor_expired` and others must not be replaced by another handler's answer.
- It depends on `postgres` directly instead of a package of its own. A server
  without PostgreSQL then downloads it, but does not compile it.

## Conformance runner

- A command that starts any program, plus HTTP. It needs nothing from the server's
  language. It is written in Dart, because this repository needs Dart anyway.
- The server under test is the shop of the protocol, not the user's app. Only with
  known operations can the runner compute what must come out.
- `/control` exists only in tests. The alternative was to make every fixture out of
  requests alone, but then a lost permission or dropped changes could not be tested.
- The runner starts and kills the process itself. A server that keeps data in memory
  can be tested without that, and the skipped checks are shown.
- Fixtures are compiled in, so that the command works outside the repository.
- Fields that the protocol does not have fail in the fixtures. Clients ignore them,
  but in a first version they are more often a leak or a typing mistake.

## Not solved

- The runner cannot make a database fail during a commit, wait 30 days or restore a
  backup. Its README says so.
- `pull-from-start` and `pull-whole-writes` expect certain pages, which the protocol
  does not demand. `--skip` leaves them out.
- The Dart server is tested only on the Dart VM. A server compiled to JavaScript is
  not.
