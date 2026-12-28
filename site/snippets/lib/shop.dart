/// What the snippets take for granted: an app's own types and API.
library;

import 'package:drift/drift.dart' hide Table;
import 'package:drift/drift.dart' as drift show Table;
import 'package:flutter/widgets.dart';

class Product {
  const Product({
    required this.id,
    required this.name,
    required this.price,
    required this.stock,
    this.version = 1,
  });

  factory Product.fromJson(Map<String, Object?> json) => Product(
    id: json['id']! as String,
    name: json['name']! as String,
    price: json['price']! as int,
    stock: json['stock']! as int,
    version: json['version'] as int? ?? 1,
  );

  final String id;
  final String name;
  final int price;
  final int stock;
  final int version;

  Product copyWith({String? name, int? price, int? stock}) => Product(
    id: id,
    name: name ?? this.name,
    price: price ?? this.price,
    stock: stock ?? this.stock,
    version: version,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'price': price,
    'stock': stock,
    'version': version,
  };
}

class Sale {
  const Sale({required this.productId, required this.count});

  factory Sale.fromJson(Map<String, Object?> json) =>
      Sale(productId: json['product']! as String, count: json['count']! as int);

  final String productId;
  final int count;

  Map<String, Object?> toJson() => {'product': productId, 'count': count};
}

class Receipt {
  const Receipt(this.number);

  final int number;
}

typedef ProductPage = ({List<Product> products, String? nextCursor});
typedef PriceList = ({Map<String, int> prices, int lastEvent});

abstract interface class Api {
  Future<List<Product>> products({String? category});
  Future<Product> product(String id);
  Future<ProductPage> search(String text, {String? after});
  Future<Receipt> sell(Sale sale, {required String id});
  Future<Product> rename(String id, String name);
  Future<PriceList> prices();
}

abstract interface class Auth {
  Future<bool> refreshToken();
  Future<String> tokenOf(String user);
}

abstract class ShopDatabase extends GeneratedDatabase {
  ShopDatabase(super.executor);

  TableInfo<drift.Table, Object?> get products;
  Future<List<Product>?> productsOf(String shop);
  Future<void> saveProducts(String shop, List<Product> products);
}

late final Api api;
late final Auth auth;
late final ShopDatabase database;

void show(Object? value) {}

class Loading extends StatelessWidget {
  const Loading({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox();
}

class TryAgain extends StatelessWidget {
  const TryAgain({required this.onTap, super.key});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => const SizedBox();
}

class ProductRow extends StatelessWidget {
  const ProductRow(this.product, {super.key});

  final Product product;

  @override
  Widget build(BuildContext context) => Text(product.name);
}
