import 'package:headwater_flutter/headwater_flutter.dart';

import 'database.dart';

/// A simulated server. Prices go up a little with every load.
class ShopApi {
  ShopApi({this.delay = const Duration(milliseconds: 800)});

  final Duration delay;
  bool online = true;
  int loads = 0;

  static const _names = {
    'c1': 'Coffee',
    't1': 'Green tea',
    'm1': 'Milk tea',
    'w1': 'Water',
  };

  Future<void> _answer() async {
    await Future<void>.delayed(delay);
    if (!online) throw const TransportFailure(TransportProblem.offline);
  }

  Future<List<Product>> products(String shop) async {
    await _answer();
    loads++;
    var price = 1000 + loads * 10;
    return [
      for (final MapEntry(key: id, value: name) in _names.entries)
        Product(
          shop: shop,
          id: id,
          name: name,
          price: price += 500,
          isFavorite: false,
        ),
    ];
  }

  Future<String> openingHours(String shop) async {
    await _answer();
    return 'Shop $shop is open 08:00 to 20:00';
  }
}
