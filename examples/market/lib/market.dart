import 'dart:async';
import 'dart:convert';

import 'package:headwater_flutter/headwater_flutter.dart';

import 'market_server.dart';

/// Everything that the app knows about the market.
class Market {
  Market(this.server);

  final MarketServer server;

  final DataClient client = DataClient();
  late final LiveHub live = LiveHub(client);

  /// Both topics use this connection.
  late final LiveSocket _socket = LiveSocket(
    connect: server.connect,
    subscribe: (topic, after) => 'join $topic',
    unsubscribe: (topic) => 'leave $topic',
    read: _read,
  );

  /// The newest price of each stock. Prices in between do not matter.
  late final LiveView<Map<String, int>, int> prices = LiveView(
    key: QueryKey(const ['prices']),
    source: _socket.topic(
      'prices',
      decode: (data) => (data! as Map<String, Object?>)['price']! as int,
    ),
    delivery: LiveDelivery.latest,
    load: (context) async {
      final (prices, number) = await server.loadPrices();
      return LiveSnapshot(prices, through: number);
    },
    apply: (prices, events) => {
      ...prices,
      for (final event in events) event.id! as String: event.data,
    },
  );

  /// The sum of all trades. Each one counts, and only once.
  late final LiveView<int, int> volume = LiveView(
    key: QueryKey(const ['volume']),
    source: _socket.topic(
      'trades',
      decode: (data) => (data! as Map<String, Object?>)['amount']! as int,
    ),
    delivery: LiveDelivery.every,
    load: (context) async {
      final (volume, number) = await server.loadVolume();
      return LiveSnapshot(volume, through: number);
    },
    apply: (volume, events) =>
        events.fold(volume, (sum, event) => sum + event.data),
  );

  static LiveFrame _read(Object? message) {
    final text = message! as String;
    final json = jsonDecode(text) as Map<String, Object?>;
    final topic = json['topic']! as String;
    if (json['type'] == 'joined') return LiveFrame(topic, const LiveReady());
    final data = json['data']! as Map<String, Object?>;
    return LiveFrame(
      topic,
      LiveEvent(
        data,
        id: data['id'],
        position: json['number']! as int,
        size: text.length * 2,
      ),
    );
  }

  Future<void> close() async {
    await client.close();
    server.close();
  }
}
