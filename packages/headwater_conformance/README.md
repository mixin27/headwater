# headwater_conformance

Tests whether a server follows the
[headwater sync protocol](https://github.com/mixin27/headwater/tree/main/protocol/v1),
in whatever language it is written. It sends the conversations of the protocol,
and then does what goes wrong in real life: the same sale 20 times at once,
readers while others write, and a server that is killed in the middle of work.

```bash
dart run headwater_conformance -- ./my-server
```

```text
ok    push-repeated (0.1s)
FAIL  duplicates-at-once
      A write that arrives many times at the same time happens once.
      Five sales of 3 leave a stock of 985, but there are 979.
```

It ends with 0 if the server is right, with 1 if it is not, and with 64 if the
arguments are wrong.

## What your server needs

The checks use a small shop that the protocol describes, so write that shop with
your server first. Besides, it takes a few actions at `/control`, such as
"empty all data". The
[guide](https://github.com/mixin27/headwater/blob/main/protocol/v1/IMPLEMENTING.md)
explains both.

**Use a database that holds nothing else.** The checks delete all data of the
server again and again.

## Starting the server

With a command after `--`, the server is started, killed and started again. The
command must be the server itself. Do not use `npm start` or a shell script that
starts it, because then only the script would be killed.

Without a command, the server has to run already. It is not killed, so two checks
are skipped. Use this for a server that keeps its data in memory.

| Option | |
|---|---|
| `--url` | The address in front of `/v1`. The default is `http://127.0.0.1:8080/sync` |
| `--control` | Where the server takes actions. The default is `/control` on the same server |
| `--only`, `--skip` | Names of checks, with commas between them |
| `--slow` | Also checks that a quiet stream stays alive. It takes a minute |
| `--list` | Shows all checks |

## In your own tests

```dart
final server = TestServer(
  url: Uri.parse('http://127.0.0.1:8080/sync'),
  control: Uri.parse('http://127.0.0.1:8080/control'),
);
await server.start();
await for (final result in runChecks(server)) {
  expect(result.status, isNot(CheckStatus.failed), reason: result.reason);
}
await server.close();
```

## What it cannot see

A server that passes can still be wrong in what no client can see from outside:

- whether receipts are really kept for 30 days
- whether the server says `unknown` when the connection to its database ends
  during a commit
- whether a page is read at one moment, if changes are dropped at that instant
- what happens after a backup is restored
- whether a user whose role changes reads everything again
- whether your own tables change together with a write, or not at all

Test these with your own database.

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
