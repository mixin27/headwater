import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'shop.dart';

// #region socket
final socket = LiveSocket(
  connect: (scope) async {
    final channel = WebSocketChannel.connect(
      Uri.parse('wss://example.com/live'),
    );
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
    final json = jsonDecode(message! as String) as Map<String, Object?>;
    final topic = json['topic']! as String;
    return switch (json['type']) {
      'joined' => LiveFrame(topic, const LiveReady()),
      'event' => LiveFrame(
        topic,
        LiveEvent(
          json['price'],
          id: json['product'],
          position: json['number']! as int,
        ),
      ),
      _ => null,
    };
  },
);
// #endregion

// #region view
final prices = LiveView<Map<String, int>, int>(
  key: QueryKey(['prices']),
  source: socket.topic('prices', decode: (price) => price! as int),
  delivery: LiveDelivery.latest,
  load: (context) async {
    final list = await api.prices();
    return LiveSnapshot(list.prices, through: list.lastEvent);
  },
  apply: (prices, events) => {
    ...prices,
    for (final event in events) event.id! as String: event.data,
  },
);
// #endregion

// #region widget
class PriceTag extends StatelessWidget {
  const PriceTag({required this.product, super.key});

  final String product;

  @override
  Widget build(BuildContext context) => LiveSelector(
    topic: prices,
    select: (state) => (state.valueOrNull?[product], state.isCurrent),
    builder: (context, selected) {
      final (price, isCurrent) = selected;
      return Text('${price ?? '…'}${isCurrent ? '' : ' (out of date)'}');
    },
  );
}
// #endregion
