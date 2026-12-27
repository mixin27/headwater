import 'package:headwater_sync/headwater_sync.dart';
import 'package:material_ui/material_ui.dart';

import 'shop.dart';
import 'till.dart';

/// Everything that this till wrote, and what became of it.
class OutboxScreen extends StatefulWidget {
  const OutboxScreen({required this.till, super.key});

  final Till till;

  @override
  State<OutboxScreen> createState() => _OutboxScreenState();
}

class _OutboxScreenState extends State<OutboxScreen> {
  late final Stream<List<OutboxEntry>> _entries = widget.till.sync
      .watchOutbox();

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: _entries,
    builder: (context, snapshot) {
      final entries = snapshot.data ?? const [];
      if (entries.isEmpty) return const Center(child: Text('Nothing yet'));
      return ListView(
        children: [
          for (final entry in entries.reversed)
            _EntryTile(entry, sync: widget.till.sync, key: ValueKey(entry.id)),
        ],
      );
    },
  );
}

class _EntryTile extends StatelessWidget {
  const _EntryTile(this.entry, {required this.sync, super.key});

  final OutboxEntry entry;
  final SyncEngine sync;

  String get _title {
    final operations = entry.operations;
    for (final OutboxOperation(:name, :input) in operations) {
      if (name == pay.name) return 'Sale of ${input['amount']} Ks';
    }
    final fields = operations.single.input['fields']! as Json;
    return 'New price ${fields['price']} Ks';
  }

  String get _state => switch (entry.status) {
    OutboxStatus.waiting => 'Waiting',
    OutboxStatus.sending => 'Sending',
    OutboxStatus.confirmed => 'Done',
    OutboxStatus.conflict =>
      'Someone set ${entry.theirs.single.data?['price']} Ks',
    OutboxStatus.uncertain => 'It is not known whether the server has it',
    OutboxStatus.rejected => switch (entry.failureCode) {
      'sold_out' => 'Refused: sold out',
      _ => 'Refused',
    },
    OutboxStatus.discarded => 'Given up',
    OutboxStatus.replaced => 'Sent again as a new one',
  };

  Map<String, Future<void> Function()> get _choices => switch (entry.status) {
    OutboxStatus.conflict => {
      'Keep mine': () => sync.resolve(entry.id, keepMine: true),
      'Keep theirs': () => sync.resolve(entry.id, keepMine: false),
    },
    // Only a person can find out, for example by looking at the stock.
    OutboxStatus.uncertain => {
      'It has it': () => sync.settle(entry.id, applied: true),
      'It does not': () => sync.settle(entry.id, applied: false),
    },
    OutboxStatus.rejected => {
      'Try again': () => sync.retry(entry.id),
      'Give up': () => sync.discard(entry.id),
    },
    _ => const {},
  };

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(_title),
    subtitle: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_state),
        if (_choices.isNotEmpty)
          Wrap(
            children: [
              for (final MapEntry(key: label, value: choose)
                  in _choices.entries)
                TextButton(onPressed: choose, child: Text(label)),
            ],
          ),
      ],
    ),
  );
}
