import 'package:headwater_server/headwater_server.dart';
import 'package:headwater_server/testing.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

typedef Sale = ({String product, int count});

/// Takes something from the stock.
final sell = ServerOperation<SyncSession, Null, Sale>(
  parse: (input, _) {
    final {'product': product as String, 'count': count as int} = input;
    if (count < 1) throw const FormatException('This is not a sale.');
    return (product: product, count: count);
  },
  run: (sale, write) async {
    final product = await write.get('products', sale.product);
    if (product == null) write.refuse('no_product');
    final stock = (product['stock']! as int) - sale.count;
    if (stock < 0) write.refuse('sold_out');
    write.put('products', sale.product, {...product, 'stock': stock});
  },
);

/// A small shop that keeps its data in memory. In an app, use a PostgresStore,
/// and check a real token.
Future<void> main() async {
  final sync = SyncServer<SyncSession, Null>(
    store: MemoryStore(null),
    authenticate: (request) {
      // Everyone who gives a name may sell here.
      final header = request.headers['authorization'] ?? '';
      final name = RegExp(r'^Bearer (\w+)$').firstMatch(header)?[1];
      if (name == null) return null;
      return SyncSession(partition: 'shop 1', principal: name);
    },
    feeds: const {
      'shop': ServerFeed(collections: {'products'}),
    },
    operations: {
      'sell': sell,
      'products.edit': recordEdits(
        collection: 'products',
        fields: {'name', 'stock'},
      ),
    },
  );

  await sync.change('shop 1', (changes) {
    changes
      ..put('products', '1', {'id': '1', 'name': 'Tea', 'stock': 10})
      ..put('products', '2', {'id': '2', 'name': 'Cake', 'stock': 4});
  });

  await shelf_io.serve(sync.handler, 'localhost', 8080);
  print('The shop is open at http://localhost:8080/sync');
}
