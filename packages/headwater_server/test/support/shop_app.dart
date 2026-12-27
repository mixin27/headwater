import 'dart:convert';
import 'dart:math';

import 'package:headwater_server/headwater_server.dart';
import 'package:headwater_server/testing.dart';
import 'package:shelf/shelf.dart';

import 'postgres.dart';
import 'shop.dart';

/// The shop with `/control`, which takes the actions that
/// `headwater_conformance` needs, see `protocol/v1/IMPLEMENTING.md`.
///
/// There is also `{"do": "disturb", "lose": 0.2, "drop": 0.2}`, which loses that
/// share of the answers after they had an effect, and of the requests before.
final class ShopApp {
  ShopApp.inMemory() : database = null {
    _shop = Shop<Object?>(MemoryStore(null));
  }

  ShopApp.inPostgres(TestDatabase this.database) {
    _shop = Shop(database!.store);
  }

  final TestDatabase? database;
  late Shop<Object?> _shop;
  final Random _random = Random();
  double _lose = 0;
  double _drop = 0;
  int _streams = 0;

  Future<void> close() => _shop.sync.close();

  Future<Response> handle(Request request) async {
    if (request.requestedUri.path == '/control') {
      return Response.ok(
        await _perform(jsonDecode(await request.readAsString()) as Json),
      );
    }
    if (_random.nextDouble() < _drop) _breakOff(request);
    if (request.requestedUri.path.endsWith('/subscribe')) {
      final response = await _shop.sync.handler(request);
      _streams++;
      return response.change(
        body: _whenDone(response.read(), () => _streams--),
      );
    }
    final isLost = _random.nextDouble() < _lose;
    final response = await _shop.sync.handler(request);
    if (isLost) _breakOff(request);
    return response;
  }

  static Stream<List<int>> _whenDone(
    Stream<List<int>> stream,
    void Function() onDone,
  ) async* {
    try {
      yield* stream;
    } finally {
      onDone();
    }
  }

  static Never _breakOff(Request request) =>
      request.hijack((channel) => channel.sink.close());

  Future<String> _perform(Json action) async {
    switch (action['do']) {
      case 'reset':
        await _shop.sync.close();
        await database?.clear();
        _shop = database == null
            ? Shop<Object?>(MemoryStore(null))
            : Shop(database!.store);
      case 'disturb':
        _lose = (action['lose'] as num? ?? 0).toDouble();
        _drop = (action['drop'] as num? ?? 0).toDouble();
      case 'streams':
        return '$_streams';
      case 'close':
        await database?.close();
      default:
        await _shop.perform(action);
    }
    return 'done';
  }
}
