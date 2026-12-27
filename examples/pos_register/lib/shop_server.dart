import 'package:headwater_sync/headwater_sync.dart';

import 'shop.dart';

/// A server that runs inside the app.
class ShopServer {
  ShopServer({this.delay = const Duration(milliseconds: 300)}) {
    for (final product in const [
      Product('1', name: 'Coffee', price: 1500, stock: 10),
      Product('2', name: 'Green tea', price: 1000, stock: 10),
      Product('3', name: 'Sandwich', price: 3500, stock: 4),
      Product('4', name: 'Cake', price: 2500, stock: 6),
    ]) {
      _save(product);
    }
  }

  /// How long half of a request takes.
  final Duration delay;

  /// Whether the server remembers what it did, and answers a repeated request
  /// in the same way without doing it again.
  bool keepsReceipts = true;

  /// Whether the next answer to a sale or edit gets lost on the way back.
  bool losesNextAnswer = false;

  /// All money that was paid.
  int takings = 0;

  final Map<String, RemoteRecord> _records = {};
  final List<RemoteRecord> _log = [];
  final Map<String, SendResult> _receipts = {};

  int stock(String id) => Product.fromJson(_records[id]!.data!).stock;

  RemoteRecord _save(Product product, [String? write]) {
    final record = RemoteRecord(
      products.ref(product.id),
      product.toJson(),
      revision: (_records[product.id]?.revision ?? 0) + 1,
      writes: {if (keepsReceipts && write != null) write},
    );
    _records[product.id] = record;
    _log.add(record);
    return record;
  }

  /// The way of one till to this server.
  SyncBackend backend(bool Function() isConnected) {
    Future<void> travel() async {
      if (!isConnected()) {
        throw const TransportFailure(TransportProblem.offline);
      }
      await Future<void>.delayed(delay);
    }

    return SyncBackend(
      send: (entry, _) async {
        await travel();
        final result = keepsReceipts
            ? _receipts[entry.id] ??= _apply(entry)
            : _apply(entry);
        if (losesNextAnswer || !isConnected()) {
          losesNextAnswer = false;
          throw const TransportFailure(TransportProblem.interrupted);
        }
        await Future<void>.delayed(delay);
        return result;
      },
      pull: (_, cursor, _) async {
        await travel();
        return PullPage(
          _log.skip(int.parse(cursor ?? '0')).toList(),
          cursor: '${_log.length}',
        );
      },
      acceptsGroups: true,
      // Only with receipts can a request be repeated.
      remembersFor: keepsReceipts ? const Duration(days: 30) : null,
    );
  }

  /// Does everything in [entry], or nothing.
  SendResult _apply(OutboxEntry entry) {
    final changed = <String, Product>{};
    var paid = 0;
    for (final OutboxOperation(:name, :input) in entry.operations) {
      if (name == pay.name) {
        paid += input['amount']! as int;
        continue;
      }
      final isSale = name == sell.name;
      final id = input[isSale ? 'product' : 'id']! as String;
      final record = _records[id]!;
      final product = changed[id] ?? Product.fromJson(record.data!);
      if (isSale) {
        final left = product.stock - (input['count']! as int);
        if (left < 0) return const SendRefused('sold_out');
        changed[id] = product.copyWith(stock: left);
      } else {
        if (entry.revisionOf(record.ref) != record.revision) {
          return SendConflict([record]);
        }
        final fields = input['fields']! as Json;
        changed[id] = Product.fromJson({...product.toJson(), ...fields});
      }
    }
    takings += paid;
    return SendAccepted(
      records: [for (final product in changed.values) _save(product, entry.id)],
    );
  }
}
