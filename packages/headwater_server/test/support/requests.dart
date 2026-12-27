import 'dart:convert';

import 'package:headwater_server/headwater_server.dart';
import 'package:shelf/shelf.dart';

typedef Server = SyncServer<SyncSession, Object?>;

Request requestOf(
  String path, {
  String as = 'anna',
  Object? body,
  Map<String, String> headers = const {},
}) => Request(
  body == null ? 'GET' : 'POST',
  Uri.parse('http://test/sync/v1/$path'),
  headers: {
    'authorization': 'Bearer $as',
    'content-type': 'application/json',
    ...headers,
  },
  body: body,
);

Future<(int, Json)> call(
  Server server,
  String path, {
  String as = 'anna',
  Object? body,
}) async {
  final response = await server.handle(requestOf(path, as: as, body: body));
  return (
    response!.statusCode,
    jsonDecode(await response.readAsString()) as Json,
  );
}

Future<List<Json>> push(
  Server server,
  List<Object?> writes, {
  String as = 'anna',
}) async {
  final (_, body) = await call(
    server,
    'push',
    as: as,
    body: jsonEncode({'writes': writes}),
  );
  return (body['results']! as List<Object?>).cast();
}

Future<(int, Json)> pull(Server server, [Object? cursor]) =>
    call(server, 'pull?feed=shop${cursor == null ? '' : '&cursor=$cursor'}');

/// Reads to the end.
Future<List<Json>> pullAll(Server server) async {
  final records = <Json>[];
  Object? cursor;
  while (true) {
    final (_, page) = await pull(server, cursor);
    records.addAll((page['records']! as List<Object?>).cast());
    if (page['hasMore'] == false) return records;
    cursor = page['cursor'];
  }
}

Json write(String id, String operation, Json input, {List<Json>? bases}) => {
  'id': id,
  'operations': [
    {'name': operation, 'version': 1, 'input': input},
  ],
  'bases': ?bases,
};

Json sell(String id, {int count = 1}) =>
    write(id, 'sell', {'id': 's-$id', 'product': '1', 'count': count});

Json product(String id, int stock) => {
  'collection': 'products',
  'id': id,
  'value': {'id': id, 'name': 'Tea', 'price': 100, 'stock': stock, 'cost': 60},
};
