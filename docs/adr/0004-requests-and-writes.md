# ADR 4: How requests run and how writes end

Status: accepted, 2026-12-26.

**One runner.** Entry reads, `noStore` reads, batches and writes share one
runner, so deadlines, retries, limits and signing in behave the same.

- The deadline covers queueing, all tries and the waits between them.
- Three tries, with random waits. A server's `Retry-After` is a minimum. If it
  is longer than the time left, the request fails at once.
- Waiting for a retry, or for a query that this one needs, frees the slot.
  Otherwise nested reads could fill every slot and wait for each other.
- Cancelled work keeps its slot until it stops, for at most 2 seconds. A source
  that ignores cancellation can then briefly exceed the limit.

**Unknown failures are not retried.** An unrecognized error could be a bug or a
write that worked. Sources must throw a specific failure to get a retry.

**Writes never throw.** The outcome is confirmed, rejected, uncertain or
cancelled. "Rejected" means certainly no effect. Everything else that is not a
clear answer is uncertain.

- An uncertain write is not sent again unless the server ignores repeats
  (`safeToRepeat`).
- Once sent, a write cannot be cancelled. Stopping halfway would not undo it.
- Changing scope or closing rejects unsent writes and makes sent ones uncertain.
- Queries are invalidated before the outcome is reported, also when uncertain.

**The Dio adapter calls a request unsent only with proof.** Dio uses
`connectionError` both for a failed connection attempt and for a connection that
broke after sending. Only a `SocketException` or a connection timeout proves the
former. Browsers give no proof, so there the write is uncertain.

**Access.** 401 calls `onUnauthenticated` once for the whole client. A refusal
is final until `changeScope`. Any lasting access failure removes the value.

**Server cache headers only tighten the policy.** `max-age` can shorten
`staleTime` but not extend it, so that the app stays in control.
