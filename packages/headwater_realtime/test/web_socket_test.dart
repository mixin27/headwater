@TestOn('vm || browser')
library;

import 'dart:async';
import 'dart:convert';

import 'package:async/async.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_realtime/headwater_realtime.dart';
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Runs over a real WebSocket on this machine, with real time.
void main() {
  test('a counter survives broken connections and lost messages', () async {
    final channel = spawnHybridUri('support/counter_server.dart');
    final server = StreamQueue(channel.stream);
    final url = 'ws://127.0.0.1:${await server.next}';

    final client = DataClient();
    final hub = LiveHub(client);
    final socket = LiveSocket(
      connect: (_) async {
        final socket = WebSocketChannel.connect(Uri.parse(url));
        await socket.ready;
        return LiveChannel(
          messages: socket.stream,
          send: socket.sink.add,
          close: () async => socket.sink.close(),
        );
      },
      subscribe: (topic, after) => 'join',
      unsubscribe: (topic) => 'leave',
      read: (message) {
        final json = jsonDecode(message! as String) as Map<String, Object?>;
        final at = json['at']! as int;
        return LiveFrame(
          'count',
          json['type'] == 'joined'
              ? LiveReady(position: at)
              : LiveEvent(1, position: at),
        );
      },
      reconnectDelay: const Duration(milliseconds: 20),
    );
    final counter = LiveView<int, int>(
      key: QueryKey(const ['count']),
      source: socket.topic('count', decode: (data) => data! as int),
      delivery: LiveDelivery.every,
      load: (_) async {
        final socket = WebSocketChannel.connect(Uri.parse('$url/count'));
        final count = int.parse(await socket.stream.first as String);
        return LiveSnapshot(count, through: count);
      },
      apply: (value, events) => value + events.length,
      policy: const LivePolicy(
        publishInterval: Duration(milliseconds: 10),
        gapWait: Duration(milliseconds: 20),
        recoveryDelay: Duration(milliseconds: 20),
        reconnectDelay: Duration(milliseconds: 20),
      ),
    );

    final done = Completer<void>();
    final wrong = <String>[];
    hub.watch(counter).listen((state) {
      if (state.hasValue && state.valueOrNull != state.position) {
        wrong.add('$state has ${state.valueOrNull}');
      }
      if (state.valueOrNull == 300 && state.status == LiveStatus.live) {
        if (!done.isCompleted) done.complete();
      }
    });
    channel.sink.add('start');
    await done.future.timeout(const Duration(seconds: 20));
    expect(wrong, isEmpty);

    await client.close();
    channel.sink.add('stop');
    final [joins, open] = (await server.next)! as List<Object?>;
    expect(joins, greaterThan(1));
    expect(open, 0, reason: 'every connection is closed');
  });
}
