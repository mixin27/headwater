import 'dart:convert';

import 'package:headwater_sync/headwater_sync.dart';

typedef Json = Map<String, Object?>;

/// A product with an amount that several tills change.
final class Product {
  const Product(this.id, {this.name = '', this.price = 0, this.stock = 0});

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

  Product copyWith({String? name, int? price, int? stock}) => Product(
    id,
    name: name ?? this.name,
    price: price ?? this.price,
    stock: stock ?? this.stock,
  );

  Json toJson() => {'id': id, 'name': name, 'price': price, 'stock': stock};

  @override
  String toString() => jsonEncode(toJson());
}

final class Sale {
  const Sale(this.id, this.product, [this.count = 1]);

  factory Sale.fromJson(Json json) => Sale(
    json['id']! as String,
    json['product']! as String,
    json['count']! as int,
  );

  final String id;
  final String product;
  final int count;

  Json toJson() => {'id': id, 'product': product, 'count': count};
}

final products = SyncCollection<Product>(
  name: 'products',
  id: (product) => product.id,
  toJson: (product) => product.toJson(),
  fromJson: Product.fromJson,
);

final sales = SyncCollection<Sale>(
  name: 'sales',
  id: (sale) => sale.id,
  toJson: (sale) => sale.toJson(),
  fromJson: Sale.fromJson,
);

final sell = SyncOperation<Sale>(
  name: 'sell',
  toJson: (sale) => sale.toJson(),
  fromJson: Sale.fromJson,
  inOrder: false,
  changes: (sale) => [
    sales.put(sale),
    products.patch(
      sale.product,
      (product) => product.copyWith(stock: product.stock - sale.count),
    ),
  ],
  withIds: (sale, ids) =>
      Sale(sale.id, ids('products', sale.product), sale.count),
);

/// A second step that only makes sense after a sale.
final pay = SyncOperation<Json>(
  name: 'pay',
  toJson: (json) => json,
  fromJson: (json) => json,
  changes: (_) => const [],
);

final productEdits = RecordEdits(products);
final mergedEdits = RecordEdits(
  products,
  name: 'products.merge',
  onConflict: OnConflict.mergeFields,
);
final forcedEdits = RecordEdits(
  products,
  name: 'products.force',
  onConflict: OnConflict.keepMine,
);
final modestEdits = RecordEdits(
  products,
  name: 'products.yield',
  onConflict: OnConflict.keepTheirs,
);

const everything = [
  SyncFeed('shop', collections: {'products', 'sales'}),
];

/// A server that applies each entry once, and can lose messages.
final class ShopServer {
  ShopServer({
    this.hasReceipts = true,
    this.returnsRecords = true,
    this.namesWrites = true,
    this.assignsIds = false,
  });

  final bool hasReceipts;
  final bool returnsRecords;
  final bool namesWrites;
  final bool assignsIds;

  final Map<RecordRef, RemoteRecord> records = {};
  final List<RemoteRecord> log = [];
  final Map<String, SendResult> receipts = {};

  /// The entries that arrived, and the ones that had an effect.
  final List<String> received = [];
  final List<String> applied = [];

  /// Decides what happens to a request before and after the server acts.
  void Function()? beforeSend;
  void Function()? afterSend;
  void Function()? beforePull;

  int pageSize = 100;

  /// Cursors before this position are not known anymore.
  int oldestCursor = 0;
  int pulls = 0;
  int _ids = 0;

  static const offline = TransportFailure(TransportProblem.offline);
  static const interrupted = TransportFailure(TransportProblem.interrupted);

  Product? product(String id) {
    final data = records[products.ref(id)]?.data;
    return data == null ? null : Product.fromJson(data);
  }

  /// Changes a record as if another device did it.
  RemoteRecord put(Product product) =>
      _save(products.ref(product.id), product.toJson());

  RemoteRecord remove(String id) => _save(products.ref(id), null);

  RemoteRecord _save(RecordRef ref, Json? data, [String? write]) {
    final revision = (records[ref]?.revision ?? 0) + 1;
    final writes = {if (namesWrites && write != null) write};
    final record = data == null
        ? RemoteRecord.removed(ref, revision: revision, writes: writes)
        : RemoteRecord(ref, data, revision: revision, writes: writes);
    records[ref] = record;
    log.add(record);
    return record;
  }

  SyncBackend backend({
    bool groups = true,
    int maxBatch = 1,
    Duration? remembersFor = const Duration(days: 30),
    bool looksUp = false,
  }) {
    final window = hasReceipts ? remembersFor : null;
    final lookUp = looksUp
        ? (OutboxEntry entry, QueryContext _) async {
            beforePull?.call();
            return receipts[entry.id];
          }
        : null;
    if (maxBatch == 1) {
      return SyncBackend(
        send: (entry, _) async {
          beforeSend?.call();
          final result = handle(entry);
          afterSend?.call();
          return result;
        },
        pull: pull,
        lookUp: lookUp,
        remembersFor: window,
        acceptsGroups: groups,
      );
    }
    return SyncBackend.batched(
      maxBatch: maxBatch,
      sendAll: (entries, _) async {
        beforeSend?.call();
        final results = {for (final entry in entries) entry.id: handle(entry)};
        afterSend?.call();
        return results;
      },
      pull: pull,
      lookUp: lookUp,
      remembersFor: window,
      acceptsGroups: groups,
    );
  }

  SendResult handle(OutboxEntry entry) {
    received.add(entry.id);
    final receipt = receipts[entry.id];
    if (receipt != null && hasReceipts) return receipt;
    return receipts[entry.id] = _apply(entry);
  }

  SendResult _apply(OutboxEntry entry) {
    final changes = <RecordRef, Json?>{};
    final ids = <RecordRef, String>{};
    Json? current(RecordRef ref) =>
        changes.containsKey(ref) ? changes[ref] : records[ref]?.data;
    for (final operation in entry.operations) {
      final input = operation.input;
      switch (operation.name) {
        case 'sell':
          final ref = products.ref(input['product']! as String);
          final data = current(ref);
          if (data == null) return const SendRefused('no_product');
          final product = Product.fromJson(data);
          final left = product.stock - (input['count']! as int);
          if (left < 0) return const SendRefused('sold_out');
          changes[ref] = product.copyWith(stock: left).toJson();
          changes[sales.ref(input['id']! as String)] = input;
        case 'pay':
          if (input['amount'] == 0) return const SendRefused('no_money');
        default:
          final ref = products.ref(input['id']! as String);
          final known = records[ref];
          if (known?.revision != entry.revisionOf(ref)) {
            return SendConflict([known ?? RemoteRecord.removed(ref)]);
          }
          final fields = input['fields']! as Json;
          switch (input['kind']) {
            case 'remove':
              changes[ref] = null;
            case 'create' when assignsIds:
              final id = 'server ${++_ids}';
              ids[ref] = id;
              changes[products.ref(id)] = {...fields, 'id': id};
            default:
              final data = current(ref);
              if (data == null && input['kind'] == 'change') {
                return const SendRefused('no_product');
              }
              changes[ref] = {...?data, ...fields};
          }
      }
    }
    applied.add(entry.id);
    final saved = [
      for (final MapEntry(:key, :value) in changes.entries)
        _save(key, value, entry.id),
    ];
    return SendAccepted(records: returnsRecords ? saved : const [], ids: ids);
  }

  /// A cursor is a position in the log. Reading from the start gives the
  /// current records first, page by page, then what changed since.
  Future<PullPage> pull(String feed, String? cursor, QueryContext _) async {
    pulls++;
    beforePull?.call();
    var snapshotEnd = 0;
    var offset = 0;
    var position = 0;
    if (cursor == null) {
      snapshotEnd = log.length;
    } else if (cursor.startsWith('snapshot')) {
      final parts = cursor.split(' ');
      snapshotEnd = int.parse(parts[1]);
      offset = int.parse(parts[2]);
    } else {
      position = int.parse(cursor);
      if (position < oldestCursor) return const PullPage.expired();
    }
    if (snapshotEnd > 0) {
      final latest = <RecordRef, RemoteRecord>{};
      for (final record in log.take(snapshotEnd)) {
        latest[record.ref] = record;
      }
      final present = latest.values.where((r) => r.data != null).toList();
      final page = present.skip(offset).take(pageSize).toList();
      final next = offset + page.length;
      return PullPage(
        [
          for (final record in page)
            RemoteRecord(record.ref, record.data!, revision: record.revision),
        ],
        cursor: next < present.length
            ? 'snapshot $snapshotEnd $next'
            : '$snapshotEnd',
        hasMore: next < present.length || log.length > snapshotEnd,
      );
    }
    final page = log.skip(position).take(pageSize).toList();
    final next = position + page.length;
    return PullPage(page, cursor: '$next', hasMore: next < log.length);
  }
}
