import 'package:headwater_server/headwater_server.dart';
import 'package:headwater_server/postgres.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

import 'shop.dart' show Sale;

// #region sell
final sell = ServerOperation<SyncSession, Session, Sale>(
  parse: (input, version) => Sale.fromJson(input),
  run: (sale, write) async {
    final product = await write.get('products', sale.productId);
    if (product == null) write.refuse('no_product');
    final stock = (product['stock']! as int) - sale.count;
    if (stock < 0) write.refuse('sold_out');
    write.put('products', sale.productId, {...product, 'stock': stock});
  },
);
// #endregion

// #region server
Future<void> serve(String url) async {
  final store = PostgresStore(
    Pool.withUrl(url),
    connect: () => Connection.openFromUrl(url),
  );
  await store.createTables();

  final sync = SyncServer<SyncSession, Session>(
    store: store,
    authenticate: (request) async {
      final user = await userOf(request.headers['authorization']);
      if (user == null) return null;
      return SyncSession(partition: user.shop, principal: user.id);
    },
    feeds: const {
      'shop': ServerFeed(collections: {'products'}),
    },
    operations: {'sell': sell},
  );

  await shelf_io.serve(sync.handler, 'localhost', 8080);
}
// #endregion

Future<({String shop, String id})?> userOf(String? authorization) =>
    throw UnimplementedError();
