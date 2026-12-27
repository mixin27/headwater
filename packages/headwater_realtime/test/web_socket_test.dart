@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:headwater/headwater.dart';
import 'package:headwater_realtime/headwater_realtime.dart';
import 'package:test/test.dart';

/// Runs over a real WebSocket on this machine, with real time.
void main() {
  test('a counter survives broken connections and lost messages', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>{};
    var count = 0;
    var joins = 0;
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
      socket.listen((message) {
        joins++;
        socket.add(jsonEncode({'type': 'joined', 'at': count}));
      }, onDone: () => sockets.remove(socket));
    });

    final client = DataClient();
    final hub = LiveHub(client);
    final socket = LiveSocket(
      connect: (_) async {
        final socket = await WebSocket.connect('ws://127.0.0.1:${server.port}');
        return LiveChannel(
          messages: socket,
          send: socket.add,
          close: socket.close,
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
      load: (_) async => LiveSnapshot(count, through: count),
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
    for (var i = 1; i <= 300; i++) {
      count = i;
      for (final socket in sockets.toList()) {
        // The client may have closed it already.
        if (socket.closeCode != null || socket.readyState != WebSocket.open) {
          continue;
        }
        // Every 40th message is lost, and now and then the connection.
        if (i % 40 != 0) socket.add(jsonEncode({'type': 'event', 'at': i}));
        if (i % 90 == 0) {
          sockets.remove(socket);
          unawaited(socket.close());
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    await done.future.timeout(const Duration(seconds: 20));
    expect(wrong, isEmpty);
    expect(joins, greaterThan(1));

    await client.close();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(sockets, isEmpty, reason: 'every connection is closed');
    await server.close(force: true);
  });
}
