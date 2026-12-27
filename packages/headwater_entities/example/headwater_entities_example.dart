import 'package:headwater/headwater.dart';
import 'package:headwater_entities/headwater_entities.dart';

typedef Product = ({int id, String name, int version});

final products = EntityType<Product>(
  'product',
  id: (product) => product.id,
  revision: (product) => product.version,
);

Future<void> main() async {
  final records = EntityStore();
  final client = DataClient(config: ClientConfig(entities: records));
  final drinks = DataQuery<List<Product>>(
    key: QueryKey(['products', 'drinks']),
    fetcher: (_) => [
      (id: 1, name: 'Cola', version: 1),
      (id: 2, name: 'Tea', version: 1),
    ],
    entities: products.list,
  );
  final cola = DataQuery<Product>(
    key: QueryKey(['product', 1]),
    fetcher: (_) => (id: 1, name: 'Cola Zero', version: 2),
    entities: products.one,
  );

  print(await client.fetch(drinks));
  // The detail is newer, so the list changes too.
  await client.fetch(cola);
  print(client.peek(drinks).valueOrNull);
  await client.close();
}
