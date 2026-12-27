import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:stream_channel/stream_channel.dart';

/// Counts to 300 and tells everyone who joined, but loses some messages and
/// connections. It sends its port first, and at the end how often someone
/// joined and how many connections are left.
Future<void> hybridMain(StreamChannel<Object?> channel) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final sockets = <WebSocket>{};
  var count = 0;
  var joins = 0;
  server.listen((request) async {
    final socket = await WebSocketTransformer.upgrade(request);
    if (request.uri.path == '/count') {
      socket.add('$count');
      return socket.close();
    }
    sockets.add(socket);
    socket.listen((_) {
      joins++;
      socket.add(jsonEncode({'type': 'joined', 'at': count}));
    }, onDone: () => sockets.remove(socket));
  });
  final messages = StreamIterator(channel.stream);
  channel.sink.add(server.port);

  await messages.moveNext();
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

  await messages.moveNext();
  await Future<void>.delayed(const Duration(milliseconds: 100));
  channel.sink.add([joins, sockets.length]);
  await server.close(force: true);
  await channel.sink.close();
}
