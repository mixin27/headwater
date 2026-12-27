# ADR 7: Live topics

Status: accepted, 2026-12-27.

## Package

- `headwater_realtime` depends on `headwater`, not only on core. Loads run as
  `noStore` reads of the client, so they share its request limits, sign-in, time
  limits and scope fence. `LiveSource` itself is in core, for adapters and fakes.
- The client gained one hook, `attach(ClientExtension)`. It has no other knowledge
  of live data.
- No WebSocket package is needed. `LiveSocket` takes any stream and send function,
  so the browser and `dart:io` differences stay in the app's `connect`. Separate
  connector packages would only wrap three lines.
- `headwater_flutter` depends on it, for `LiveBuilder` and `LiveSelector`. It is
  pure Dart, and unused code is removed from an app.

## Order and recovery

- Positions are contiguous integers from the server, or absent. Events without
  one can never reach `live`, only `unverified`.
- A topic is `live` only if the last event in an unbroken row reaches the newest
  position known from any event, confirmation or heartbeat. That position is kept
  when events are given up and when a connection is lost.
- Order of attempts for a gap: wait 250 ms for a late event, ask the source to
  repeat once per position, load.
- Loaded data is shown as soon as it joins with the held events up to the next
  gap. The spec wanted it held back until everything is there. But data through
  one position is a real state of the server, newer than what is shown, and still
  marked as recovering. Under constant loss, waiting for completeness would show
  nothing new.
- Newest values (`latest`) show even while others are missing, because each is
  right by itself. They are applied again on top of the loaded data.
- Data older than what is shown is refused. A server that starts to count again
  must say so with an epoch, or the topic ends as degraded.
- After five loads without success the topic is degraded and tries once a minute.
  It never stops for good, because a till stays open all day. Refused access and
  wrong setup do stop it, until `revalidate`.

## Pressure

- Applying is synchronous, so a full buffer is first applied at once. Events wait
  only while data is missing or while a feed's own future is running.
- If that is not enough: a source that can wait is paused, except while the topic
  waits for a missing event. Otherwise the events are given up and count as
  missing. Nothing is dropped without that mark.
- Limits are per topic and for the hub. In the hub the largest topic gives way.
- Dart cannot measure objects, so bytes count only if the source states a size.

## Not a worker

The spec lists execution in a worker. Measured on this machine, reading the JSON
and applying it take about 2.6 µs per event, 5% of a core at 20,000 events a
second. Sending each event to another isolate would cost a copy as well. A source
can still decode elsewhere before it emits. Revisit with a real protocol and a
slow phone.

## Client: repeated invalidation

A feed that only says "something changed" can invalidate faster than a request
completes. Before, each one replaced the running request, so nothing new ever
showed. Now the first replaces it, and later ones let the replacement finish. Its
result is shown as stale and one more request follows. Reads that began after the
invalidation wait for that one.

## Not solved

- A topic's value is not saved on disk. After a restart it loads again.
- A lost last event is noticed only by a heartbeat, a new event or a reconnect.
- `LiveView` with `every` and events without positions needs a quiet moment to
  load. A busy one ends as degraded.
