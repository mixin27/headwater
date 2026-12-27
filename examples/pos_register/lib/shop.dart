import 'package:headwater_sync/headwater_sync.dart';

typedef Json = Map<String, Object?>;

/// Something to sell. Prices are in Ks.
class Product {
  const Product(
    this.id, {
    required this.name,
    required this.price,
    required this.stock,
  });

  factory Product.fromJson(Json json) => Product(
    json['id']! as String,
    name: json['name']! as String,
    price: json['price']! as int,
    stock: json['stock']! as int,
  );

  final String id;
  final String name;
  final int price;
  final int stock;

  Product copyWith({int? price, int? stock}) => Product(
    id,
    name: name,
    price: price ?? this.price,
    stock: stock ?? this.stock,
  );

  Json toJson() => {'id': id, 'name': name, 'price': price, 'stock': stock};
}

/// One line of a receipt.
class SaleLine {
  const SaleLine({required this.product, required this.count});

  factory SaleLine.fromJson(Json json) => SaleLine(
    product: json['product']! as String,
    count: json['count']! as int,
  );

  final String product;
  final int count;

  Json toJson() => {'product': product, 'count': count};
}

final products = SyncCollection<Product>(
  name: 'products',
  id: (product) => product.id,
  toJson: (product) => product.toJson(),
  fromJson: Product.fromJson,
);

/// Takes from the stock. It names the amount that was sold, not the amount that
/// is left, so two tills can sell the same product at the same time.
final sell = SyncOperation<SaleLine>(
  name: 'sell',
  toJson: (line) => line.toJson(),
  fromJson: SaleLine.fromJson,
  inOrder: false,
  changes: (line) => [
    products.patch(
      line.product,
      (product) => product.copyWith(stock: product.stock - line.count),
    ),
  ],
);

/// The money that a customer paid. It changes nothing on this screen.
final pay = SyncOperation<int>(
  name: 'pay',
  toJson: (amount) => {'amount': amount},
  fromJson: (json) => json['amount']! as int,
  changes: (_) => const [],
);

/// Edits of prices. A sale in between does no harm, but two new prices do.
final edits = RecordEdits(products, onConflict: OnConflict.mergeFields);
