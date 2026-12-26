import 'package:drift/drift.dart';

part 'database.g.dart';

/// Products of one shop. [isFavorite] exists only on this device.
class Products extends Table {
  TextColumn get shop => text()();
  TextColumn get id => text()();
  TextColumn get name => text()();
  IntColumn get price => integer()();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();

  @override
  Set<Column<Object>> get primaryKey => {shop, id};
}

/// The app's own database. headwater adds its tables to the same file, without
/// a migration here.
@DriftDatabase(tables: [Products])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  @override
  int get schemaVersion => 1;

  Future<List<Product>> productsOf(String shop) =>
      (select(products)
            ..where((p) => p.shop.equals(shop))
            ..orderBy([(p) => OrderingTerm(expression: p.name)]))
          .get();

  /// Saves loaded products, removes the others, and keeps favorites.
  Future<void> saveProducts(String shop, List<Product> loaded) async {
    final ids = [for (final product in loaded) product.id];
    await (delete(
      products,
    )..where((p) => p.shop.equals(shop) & p.id.isNotIn(ids))).go();
    await batch((batch) {
      batch.insertAllOnConflictUpdate(products, [
        for (final product in loaded)
          ProductsCompanion.insert(
            shop: shop,
            id: product.id,
            name: product.name,
            price: product.price,
          ),
      ]);
    });
  }

  Future<void> toggleFavorite(Product product) =>
      (update(products)..where(
            (p) => p.shop.equals(product.shop) & p.id.equals(product.id),
          ))
          .write(ProductsCompanion(isFavorite: Value(!product.isFavorite)));

  Future<void> deleteShop(String shop) =>
      (delete(products)..where((p) => p.shop.equals(shop))).go();
}
