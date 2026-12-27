import 'dart:math';

import 'package:headwater_server/headwater_server.dart';

/// The shop that `protocol/v1/README.md` describes.
final class ShopSession extends SyncSession {
  const ShopSession({
    required super.partition,
    required super.principal,
    required this.isManager,
    required this.isRevoked,
  }) : super(access: isManager ? 'manager' : 'seller');

  final bool isManager;
  final bool isRevoked;
}

typedef Sale = ({String id, String product, int count});

const users = {
  'anna': (shop: '1', isManager: true),
  'ben': (shop: '1', isManager: false),
  'carl': (shop: '2', isManager: true),
};

final _random = Random();

String _text(Object? value) =>
    value is String && value.isNotEmpty ? value : throw const FormatException();

/// `2` and `2.0` are the same number in JSON.
int _count(Object? value) =>
    value is num && value >= 1 && value == value.roundToDouble()
    ? value.toInt()
    : throw const FormatException();

final class Shop<Db> {
  Shop(
    this.store, {
    this.hintInterval = const Duration(milliseconds: 10),
    this.changeDays = 30,
    this.extra = const {},
  }) {
    sync = _start();
  }

  final SyncStore<Db> store;
  final Duration hintInterval;
  final int changeDays;
  final Map<String, ServerOperation<ShopSession, Db, Object?>> extra;
  final Set<String> revoked = {};
  final List<Object> errors = [];
  late SyncServer<ShopSession, Db> sync;

  SyncServer<ShopSession, Db> _start() => SyncServer(
    store: store,
    authenticate: (request) {
      final name = request.headers['authorization']?.replaceFirst(
        'Bearer ',
        '',
      );
      final user = users[name];
      if (user == null) return null;
      return ShopSession(
        partition: user.shop,
        principal: name!,
        isManager: user.isManager,
        isRevoked: revoked.contains(name),
      );
    },
    feeds: {
      'shop': ServerFeed(
        collections: const {'products', 'sales'},
        mayRead: (session) => !session.isRevoked,
        view: (record, value, session) =>
            session.isManager || record.collection != 'products'
            ? value
            : ({...value}..remove('cost')),
      ),
    },
    operations: {
      'sell': ServerOperation<ShopSession, Db, Sale>(
        parse: (input, _) => (
          id: _text(input['id']),
          product: _text(input['product']),
          count: _count(input['count']),
        ),
        mayRun: (session, _) => !session.isRevoked,
        run: (sale, write) async {
          final product = await write.get('products', sale.product);
          if (product == null) write.refuse('no_product');
          final stock = (product['stock']! as num) - sale.count;
          if (stock < 0) write.refuse('sold_out');
          write
            ..put('products', sale.product, {...product, 'stock': stock})
            ..put('sales', sale.id, {
              'id': sale.id,
              'product': sale.product,
              'count': sale.count,
            });
        },
      ),
      'pay': ServerOperation<ShopSession, Db, Object?>(
        parse: (input, _) => input['amount'],
        mayRun: (session, _) => !session.isRevoked,
        run: (amount, write) {
          if (amount == 0) write.refuse('no_money');
        },
      ),
      'products.edit': recordEdits<ShopSession, Db>(
        collection: 'products',
        fields: const {'name', 'price', 'stock', 'cost'},
        mayEdit: (session, _) => session.isManager && !session.isRevoked,
        assignId: (id) =>
            id.startsWith('new-') ? 'p-${_random.nextInt(1 << 32)}' : id,
      ),
      'break': ServerOperation<ShopSession, Db, Object?>(
        parse: (input, _) => input,
        run: (_, _) => throw StateError('Nobody expected this.'),
      ),
      ...extra,
    },
    hintInterval: hintInterval,
    changeDays: changeDays,
    onError: (error, _, _) => errors.add(error),
  );

  /// Does what a fixture says happens on the server.
  Future<void> perform(Json action) async {
    final record = action['record'] as Json?;
    final collection = record?['collection'] as String?;
    final id = record?['id'] as String?;
    final shop = action['shop'] as String? ?? '1';
    switch (action['do']) {
      case 'put':
        await sync.change(
          shop,
          (changes) => changes.put(collection!, id!, record!['value']! as Json),
        );
      case 'remove':
        await sync.change(shop, (changes) => changes.remove(collection!, id!));
      case 'restart':
        await sync.close();
        sync = _start();
      case 'forget':
        await store.prune(
          changes: DateTime.now().add(const Duration(minutes: 1)),
          receipts: DateTime.utc(1970),
        );
      case 'revoke':
        revoked.add(action['user']! as String);
      case final unknown:
        throw ArgumentError.value(unknown, 'do');
    }
  }
}
