import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:headwater_sync/headwater_sync.dart';
import 'package:material_ui/material_ui.dart';

import 'shop.dart';
import 'till.dart';

class SellScreen extends StatefulWidget {
  const SellScreen({required this.till, super.key});

  final Till till;

  @override
  State<SellScreen> createState() => _SellScreenState();
}

class _SellScreenState extends State<SellScreen> {
  /// How many of each product, by ID.
  final Map<String, int> _cart = {};
  late final Stream<SyncStatus> _status = widget.till.sync.watchStatus();

  Future<void> _charge(Map<Product, int> cart) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await widget.till.charge(cart);
    } on StorageFailure {
      messenger.showSnackBar(
        const SnackBar(content: Text('Not sold: this device cannot save it')),
      );
      return;
    }
    if (mounted) setState(_cart.clear);
  }

  Future<void> _editPrice(Product product) async {
    final text = TextEditingController(text: '${product.price}');
    final price = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Price of ${product.name}'),
        content: TextField(
          controller: text,
          autofocus: true,
          keyboardType: TextInputType.number,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, int.tryParse(text.text)),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (price != null) await widget.till.setPrice(product, price);
  }

  @override
  Widget build(BuildContext context) => QueryBuilder(
    query: widget.till.catalog,
    builder: (context, snapshot) {
      final records = snapshot.valueOrNull;
      if (records == null) {
        return Center(
          child: snapshot.isLoading
              ? const CircularProgressIndicator()
              : const Text('Connect once to load the products'),
        );
      }
      final cart = {
        for (final record in records) record.value: ?_cart[record.id],
      };
      return Column(
        children: [
          StreamBuilder(
            stream: _status,
            builder: (context, status) => StatusLine(status.data),
          ),
          Expanded(
            child: ListView(
              children: [
                for (final record in records)
                  ListTile(
                    leading: Icon(
                      record.isPending ? Icons.schedule : Icons.check,
                      semanticLabel: record.isPending ? 'Not sent' : 'Sent',
                    ),
                    title: Text(record.value.name),
                    subtitle: Text(
                      '${record.value.price} Ks · ${record.value.stock} left',
                    ),
                    trailing: IconButton(
                      tooltip: 'Change price of ${record.value.name}',
                      icon: const Icon(Icons.edit),
                      onPressed: () => _editPrice(record.value),
                    ),
                    onTap: () => setState(
                      () => _cart[record.id] = (_cart[record.id] ?? 0) + 1,
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    cart.isEmpty
                        ? 'Tap products to sell them'
                        : [
                            for (final line in cart.entries)
                              '${line.value} × ${line.key.name}',
                          ].join(', '),
                  ),
                ),
                FilledButton(
                  onPressed: cart.isEmpty ? null : () => _charge(cart),
                  child: Text('Charge ${Till.total(cart)} Ks'),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

/// Says whether the server has everything.
class StatusLine extends StatelessWidget {
  const StatusLine(this.status, {super.key});

  final SyncStatus? status;

  @override
  Widget build(BuildContext context) => Text(switch (status) {
    null => '',
    SyncStatus(:final needsAttention) when needsAttention > 0 =>
      'Look at the outbox: $needsAttention',
    SyncStatus(:final unsent) when unsent > 0 =>
      'Saved here, not sent yet: $unsent',
    SyncStatus(failure: != null) => 'No connection',
    _ => 'The server has everything',
  });
}
