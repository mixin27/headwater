# ADR 3: Commands and atomic groups

Status: accepted, 2026-12-26. The client side is built, see
[ADR 8](0008-offline-writes.md). The server side is [ADR 10](0010-sync-protocol.md).

The spec offers only create, patch and delete, with a separate result for each
operation. That is unsafe for a point of sale:

- Two tills that each patch stock from 10 to 9 lose a sale. A sale is a change
  of -1, not a new total.
- A sale, its lines and its payment could be accepted separately, leaving a sale
  without a payment.

Decision:

1. Add a `command` operation: a named action with arguments, such as "sell 2 of
   item X". The server applies it to current data. The client supplies a local
   preview, recomputed whenever the base changes.
2. Add operation groups. The server accepts or rejects a whole group in one
   transaction. An adapter whose backend cannot do this must say so, and the
   client then refuses groups instead of splitting them.

Replay rules do not change, except that the stable ID and the server's receipt
belong to the entry, which is one operation or one group. `examples/pos_register`
shows both with two tills and a crash.
