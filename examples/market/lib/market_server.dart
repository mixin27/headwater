import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:headwater_flutter/headwater_flutter.dart';

/// A server that runs inside the app. It numbers its messages and can lose
/// them on the way.
class MarketServer {
  MarketServer({this.stocks = 500, int seed = 1}) : _random = Random(seed) {
    for (var i = 0; i < stocks; i++) {
      final price = 1000 + _random.nextInt(50000);
      opening['S$i'] = price;
      _prices['S$i'] = price;
    }
    _timer = Timer.periodic(const Duration(milliseconds: 20), (_) => _trade());
  }

  final int stocks;
  final Random _random;
  late final Timer _timer;

  /// Prices in cents when the market opened.
  final Map<String, int> opening = {};
  final Map<String, int> _prices = {};
  int _volume = 0;
  int _priceNumber = 0;
  int _tradeNumber = 0;
  double _due = 0;

  /// Trades per second.
  int rate = 500;

  /// The share of messages that never arrive, from 0 to 1.
  double loss = 0;

  /// Whether requests succeed.
  bool answers = true;

  /// How long a request takes.
  Duration delay = const Duration(milliseconds: 150);

  /// Messages that were lost.
  int lost = 0;

  /// How often someone connected.
  int connects = 0;

  Map<String, int> get prices => Map.of(_prices);
  int get volume => _volume;

  final Set<_Connection> _connections = {};

  Future<LiveChannel> connect(DataScope scope) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    connects++;
    final connection = _Connection();
    _connections.add(connection);
    return LiveChannel(
      messages: connection.messages.stream,
      send: (message) => _onMessage(connection, message! as String),
      close: () => _connections.remove(connection),
    );
  }

  /// Ends every connection.
  void breakConnections() {
    for (final connection in _connections.toList()) {
      unawaited(connection.messages.close());
    }
    _connections.clear();
  }

  Future<(Map<String, int>, int)> loadPrices() =>
      _answer(() => (Map.of(_prices), _priceNumber));

  Future<(int, int)> loadVolume() => _answer(() => (_volume, _tradeNumber));

  void close() {
    _timer.cancel();
    breakConnections();
  }

  Future<T> _answer<T>(T Function() read) async {
    await Future<void>.delayed(delay * 0.5);
    if (!answers) throw const TransportFailure(TransportProblem.offline);
    // Read in the middle, as a real server does. More trades follow before the
    // answer arrives.
    final result = read();
    await Future<void>.delayed(delay * 0.5);
    return result;
  }

  void _onMessage(_Connection connection, String message) {
    final [action, topic] = message.split(' ');
    if (action == 'leave') {
      connection.topics.remove(topic);
      return;
    }
    connection.topics.add(topic);
    connection.messages.add(jsonEncode({'topic': topic, 'type': 'joined'}));
  }

  void _trade() {
    _due += rate / 50;
    for (; _due >= 1; _due--) {
      final id = 'S${_random.nextInt(stocks)}';
      final price = max(1, _prices[id]! + _random.nextInt(201) - 100);
      final amount = 1 + _random.nextInt(100);
      _prices[id] = price;
      _volume += amount;
      _send('prices', ++_priceNumber, {'id': id, 'price': price});
      _send('trades', ++_tradeNumber, {'amount': amount});
    }
  }

  void _send(String topic, int number, Map<String, Object?> data) {
    if (_connections.isEmpty) return;
    if (loss > 0 && _random.nextDouble() < loss) {
      lost++;
      return;
    }
    final message = jsonEncode({
      'topic': topic,
      'type': 'event',
      'number': number,
      'data': data,
    });
    for (final connection in _connections) {
      if (connection.topics.contains(topic)) connection.messages.add(message);
    }
  }
}

class _Connection {
  // Closed by the server when the connection breaks.
  // ignore: close_sinks
  final StreamController<Object?> messages = StreamController();
  final Set<String> topics = {};
}
