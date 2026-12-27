import 'dart:async';

import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:material_ui/material_ui.dart';

import 'market.dart';

class MarketScreen extends StatelessWidget {
  const MarketScreen({required this.market, super.key});

  final Market market;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Market'),
      actions: [
        LiveSelector(
          topic: market.prices,
          select: (state) => state.status,
          builder: (context, status) => StatusChip(status),
        ),
        const SizedBox(width: 16),
      ],
    ),
    body: SafeArea(
      child: Column(
        children: [
          ControlPanel(market: market),
          Numbers(market: market),
          const Divider(height: 1),
          Expanded(child: StockList(market: market)),
        ],
      ),
    ),
  );
}

class StatusChip extends StatelessWidget {
  const StatusChip(this.status, {super.key});

  final LiveStatus status;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (text, color) = switch (status) {
      LiveStatus.connecting => ('Connecting', colors.tertiaryContainer),
      LiveStatus.recovering => (
        'Loading what is missing',
        colors.tertiaryContainer,
      ),
      LiveStatus.live => ('Live', colors.primaryContainer),
      LiveStatus.unverified => ('Live, unchecked', colors.primaryContainer),
      LiveStatus.degraded => ('Prices may be wrong', colors.errorContainer),
    };
    return Chip(label: Text(text), backgroundColor: color);
  }
}

/// Changes how the simulated server behaves.
class ControlPanel extends StatefulWidget {
  const ControlPanel({required this.market, super.key});

  final Market market;

  @override
  State<ControlPanel> createState() => _ControlPanelState();
}

class _ControlPanelState extends State<ControlPanel> {
  @override
  Widget build(BuildContext context) {
    final server = widget.market.server;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Wrap(
        spacing: 16,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          DropdownButton<int>(
            value: server.rate,
            items: [
              for (final rate in const [0, 50, 500, 1000])
                DropdownMenuItem(value: rate, child: Text('$rate trades/s')),
            ],
            onChanged: (rate) => setState(() => server.rate = rate!),
          ),
          DropdownButton<double>(
            value: server.loss,
            items: [
              for (final loss in const [0.0, 0.0002, 0.001, 0.01])
                DropdownMenuItem(
                  value: loss,
                  child: Text('Lost messages: ${loss * 100}%'),
                ),
            ],
            onChanged: (loss) => setState(() => server.loss = loss!),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Server answers'),
              Switch(
                value: server.answers,
                onChanged: (answers) => setState(() {
                  server.answers = answers;
                }),
              ),
            ],
          ),
          FilledButton.tonal(
            onPressed: server.breakConnections,
            child: const Text('Break connection'),
          ),
        ],
      ),
    );
  }
}

/// What the topic did so far, refreshed once a second.
class Numbers extends StatefulWidget {
  const Numbers({required this.market, super.key});

  final Market market;

  @override
  State<Numbers> createState() => _NumbersState();
}

class _NumbersState extends State<Numbers> {
  late final Timer _timer = Timer.periodic(
    const Duration(seconds: 1),
    (_) => setState(() {}),
  );
  int _received = 0;

  @override
  void initState() {
    super.initState();
    _timer;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final market = widget.market;
    final stats = market.live.stats[market.prices.key];
    if (stats == null) return const SizedBox();
    final perSecond = stats.received - _received;
    _received = stats.received;
    final recovery = stats.lastRecovery;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LiveBuilder(
            topic: market.volume,
            builder: (context, state) => Text(
              'Volume: ${state.valueOrNull ?? '…'}'
              '${state.isCurrent ? '' : ' (out of date)'}. '
              'Server: ${market.server.volume}',
            ),
          ),
          Text(
            'Events in the last second: $perSecond, '
            'replaced by newer ones: ${stats.replaced}',
          ),
          Text(
            'Messages lost: ${market.server.lost}, gaps: ${stats.gaps}, '
            'loads: ${stats.loads}, connections: ${stats.connections}',
          ),
          Text(
            'Most waiting: ${stats.maxWaitingEvents}, '
            'last recovery: ${recovery?.inMilliseconds ?? '–'} ms',
          ),
        ],
      ),
    );
  }
}

/// The stocks, those that rose most first.
class StockList extends StatefulWidget {
  const StockList({required this.market, super.key});

  final Market market;

  @override
  State<StockList> createState() => _StockListState();
}

class _StockListState extends State<StockList> {
  final ScrollController _scroll = ScrollController();
  late final Timer _timer;
  late List<String> _order = widget.market.server.opening.keys.toList();

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _sort());
  }

  @override
  void dispose() {
    _timer.cancel();
    _scroll.dispose();
    super.dispose();
  }

  /// Rows must not move away from under a finger, so the order changes only at
  /// the top and at rest, and not with every price.
  void _sort() {
    if (!_scroll.hasClients ||
        _scroll.offset > 0 ||
        _scroll.position.isScrollingNotifier.value) {
      return;
    }
    final prices = widget.market.live.peek(widget.market.prices).valueOrNull;
    if (prices == null) return;
    final opening = widget.market.server.opening;
    final change = {
      for (final MapEntry(key: id, value: price) in prices.entries)
        id: price / opening[id]!,
    };
    setState(() {
      _order = [..._order]..sort((a, b) => change[b]!.compareTo(change[a]!));
    });
  }

  @override
  Widget build(BuildContext context) => ListView.builder(
    controller: _scroll,
    itemExtent: 56,
    itemCount: _order.length,
    itemBuilder: (context, index) {
      final id = _order[index];
      return StockRow(key: ValueKey(id), market: widget.market, id: id);
    },
  );
}

class StockRow extends StatelessWidget {
  const StockRow({required this.market, required this.id, super.key});

  final Market market;
  final String id;

  @override
  Widget build(BuildContext context) {
    final opening = market.server.opening[id]!;
    return LiveSelector(
      topic: market.prices,
      select: (state) => state.valueOrNull?[id],
      builder: (context, price) => ListTile(
        title: Text(id),
        trailing: Text(
          price == null ? '…' : (price / 100).toStringAsFixed(2),
          style: TextStyle(
            fontSize: 16,
            color: price == null || price == opening
                ? null
                : price > opening
                ? Colors.green.shade700
                : Colors.red.shade700,
          ),
        ),
      ),
    );
  }
}
