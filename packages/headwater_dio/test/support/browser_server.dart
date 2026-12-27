import 'dart:io';

import 'package:stream_channel/stream_channel.dart';

/// A JSON server for a page of another origin. It sends its port first, and
/// then a line for every request.
Future<void> hybridMain(StreamChannel<Object?> channel) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  channel.sink.add(server.port);
  server.listen((request) async {
    final response = request.response;
    final path = request.uri.path;
    // A page may not read the answer without these.
    if (path != '/closed') {
      response.headers
        ..set('access-control-allow-origin', '*')
        ..set('access-control-allow-headers', '*')
        ..set('access-control-expose-headers', 'etag, retry-after');
    }
    if (request.method == 'OPTIONS') return response.close();
    final match = request.headers.value('if-none-match');
    final id = request.headers.value('idempotency-key');
    channel.sink.add('${request.method} $path ${match ?? id}');
    switch (path) {
      case '/item' when match == '"v1"':
        response.statusCode = 304;
      case '/busy':
        response
          ..statusCode = 503
          ..headers.set('retry-after', '7');
      case '/never':
        return;
      case '/broken':
        await request.drain<void>();
        (await response.detachSocket(writeHeaders: false)).destroy();
        return;
      case _:
        response.headers
          ..contentType = ContentType.json
          ..set('etag', '"v1"');
        response.write('{"name":"Tea"}');
    }
    await response.close();
  });
}
