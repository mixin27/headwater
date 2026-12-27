# headwater_realtime

Live updates for [headwater](https://pub.dev/packages/headwater). A topic stays
connected while someone needs it, notices when a change is missing, and loads
what it missed. It never shows a value that the server did not have.

```dart
import 'package:headwater/headwater.dart';
import 'package:headwater_realtime/headwater_realtime.dart';

final client = DataClient();
final live = LiveHub(client);

final book = LiveView<OrderBook, BookChange>(
  key: QueryKey(['book', 'ABC']),
  source: socket.topic('book/ABC', decode: BookChange.fromJson),
  delivery: LiveDelivery.every,
  load: (context) async {
    final book = await api.book('ABC');
    return LiveSnapshot(book, through: book.sequence);
  },
  apply: (book, events) => book.withChanges(events),
);

live.watch(book).listen((state) {
  render(state.valueOrNull, isOutdated: !state.isCurrent);
});
```

Create one hub for each client. It follows `changeScope`, `revalidate` and
`close`.

## How it stays correct

1. The topic subscribes first and keeps the events that arrive.
2. It loads the data, which says up to which event it is complete.
3. It drops the events that the data has already, and applies the rest.
4. If a number is missing, it waits a moment, asks the source to repeat it if it
   can, and otherwise loads the data again. The old value stays, marked as out of
   date.

This needs two things from your server: events of a topic are numbered without
gaps, and the loaded data says which number it includes. Never make up numbers
from a time.

| `LiveStatus` | Meaning |
|---|---|
| `connecting` | There is no connection. The value can be old |
| `recovering` | Connected, but changes are missing and are being loaded |
| `live` | Connected, and nothing is missing |
| `unverified` | Connected, but the events have no numbers, so a lost one would not be noticed |
| `degraded` | Changes are missing and loading failed. It is tried again every minute |

If the last event before a quiet time is lost, nothing follows that would show
it. Send the newest number now and then with a `LiveHeartbeat`.

## Which events count

| `LiveDelivery` | For | If there are many |
|---|---|---|
| `latest` | Whole newest values, such as prices. Give each event the `id` of its thing | Only the last one for each ID is applied |
| `every` | Changes that add up, such as amounts | All are applied, in order. If too many wait, the data is loaded again |

If one message holds the values of several things, use `every`: the message is
one event with one number.

## Updating shared records

A `LiveFeed` hands events to your code instead of keeping a value. With
[headwater_entities](https://pub.dev/packages/headwater_entities) every screen
follows:

```dart
final changes = LiveFeed<ProductChange>(
  key: QueryKey(['product changes']),
  source: socket.topic('products', decode: ProductChange.fromJson),
  delivery: LiveDelivery.every,
  onEvents: (context, events) {
    for (final event in events) {
      records.commit(
        [products.put(event.data.product)],
        operationId: event.data.operationId, // recognizes your own writes
      );
    }
  },
  reload: (context) {
    client.invalidateTags({'products'}); // something was missed
    return null;
  },
);

final subscription = live.watch(changes).listen((_) {});
```

`reload` also runs once after the first connection, because data may have changed
between loading and subscribing. If your server only says *that* something
changed, call `invalidateTags` in `onEvents` too.

While a feed keeps your queries up to date, give them a long `staleTime`, so that
they do not load again without a reason.

## Connecting

`LiveSocket` shares one connection between topics. It works with any WebSocket
package, for example `web_socket_channel`:

```dart
final socket = LiveSocket(
  connect: (scope) async {
    final channel = WebSocketChannel.connect(await urlWithToken(scope));
    await channel.ready;
    return LiveChannel(
      messages: channel.stream,
      send: channel.sink.add,
      close: channel.sink.close,
    );
  },
  subscribe: (topic, after) => jsonEncode({'join': topic}),
  unsubscribe: (topic) => jsonEncode({'leave': topic}),
  read: (message) {
    final json = jsonDecode(message as String) as Map<String, Object?>;
    final topic = json['topic']! as String;
    return switch (json['type']) {
      'joined' => LiveFrame(topic, const LiveReady()),
      'event' => LiveFrame(
        topic,
        LiveEvent(json['data'], position: json['number']! as int),
      ),
      _ => null,
    };
  },
);
```

`connect` runs for each new connection, so get a valid token in there. Waits
between attempts grow up to 30 seconds and are partly random.

Other sources:

- `LiveSource.from` for any function that returns a stream, such as the listener
  of a database service.
- `pollingSource` for a server that you have to ask.
- `readServerSentEvents` to read a `text/event-stream` response. Yield its
  messages from `LiveSource.from`.

## Limits

Listeners hear at most every 100 ms, whatever the number of events. All events in
between are still applied. At most 4,096 events or 4 MiB wait for each topic, and
32,768 events or 32 MiB for all of them. Bytes count only if you set
`LiveEvent.size`. Change these with `LivePolicy` and `LiveHub`.

A topic closes its connection 10 seconds after its last listener. A paused
listener keeps only the newest state.

`live.stats` counts events, gaps, loads and the most that ever waited.

## Good to know

- `apply` must return a new value and have no side effects.
- Events are applied where your code runs, not in another isolate.
- If your server can start to count again, for example after a restart, send
  something that identifies the numbering as `LiveReady.epoch`.
- If the server refuses access, the value is removed. Call `client.revalidate()`
  after the user signed in again.

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
