import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/model.dart';
import 'package:material_ui/material_ui.dart';

import 'inspector.dart';
import 'requests.dart';
import 'tables.dart';
import 'words.dart';

/// Everything about one client.
class InspectorPanel extends StatefulWidget {
  const InspectorPanel(this.inspector, {required this.copy, super.key});

  final Inspector inspector;
  final void Function(String text) copy;

  @override
  State<InspectorPanel> createState() => _InspectorPanelState();
}

class _InspectorPanelState extends State<InspectorPanel> {
  /// The parts that have a tab, with their titles.
  static const _tabs = {
    'queries': 'Queries',
    'records': 'Records',
    'live': 'Live',
    'sync': 'Sync',
  };

  String _filter = '';

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.inspector,
    builder: (context, _) {
      final inspector = widget.inspector;
      if (inspector.problem case final problem?) return _Problem(problem);
      final shown = {
        for (final MapEntry(key: name, value: title) in _tabs.entries)
          for (final part in inspector.parts)
            if (part.name == name) title: part,
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Toolbar(
            inspector,
            copy: widget.copy,
            onFilter: (text) => setState(() => _filter = text.toLowerCase()),
          ),
          _Numbers(inspector),
          Expanded(
            child: DefaultTabController(
              // Parts can come and go while the app runs.
              key: ValueKey(shown.keys.join()),
              length: shown.length + 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TabBar(
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    tabs: [
                      const Tab(text: 'Requests'),
                      for (final title in shown.keys) Tab(text: title),
                      const Tab(text: 'Events'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        RequestList(inspector, filter: _filter),
                        for (final part in shown.values)
                          PartTable(part, filter: _filter),
                        EventList(inspector.events, filter: _filter),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );
}

class _Problem extends StatelessWidget {
  const _Problem(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(text, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        const SelectableText('connectDevTools(client);'),
        const SizedBox(height: 8),
        const Text('Call this where you create the client.'),
      ],
    ),
  );
}

class _Toolbar extends StatelessWidget {
  const _Toolbar(this.inspector, {required this.copy, required this.onFilter});

  final Inspector inspector;
  final void Function(String text) copy;
  final ValueChanged<String> onFilter;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (inspector.clients.length > 1)
          DropdownButton<int>(
            value: inspector.selected,
            isDense: true,
            items: [
              for (final client in inspector.clients)
                DropdownMenuItem(value: client.id, child: Text(client.name)),
            ],
            onChanged: (id) => inspector.select(id!),
          ),
        OutlinedButton.icon(
          onPressed: inspector.toggleRecording,
          icon: Icon(
            inspector.isRecording ? Icons.stop : Icons.fiber_manual_record,
          ),
          label: Text(inspector.isRecording ? 'Stop' : 'Record'),
        ),
        OutlinedButton.icon(
          onPressed: inspector.clear,
          icon: const Icon(Icons.block),
          label: const Text('Clear'),
        ),
        OutlinedButton.icon(
          onPressed: () => copy(inspector.report.toJsonText()),
          icon: const Icon(Icons.copy),
          label: const Text('Copy report'),
        ),
        SizedBox(
          width: 220,
          child: TextField(
            onChanged: onFilter,
            decoration: const InputDecoration(
              isDense: true,
              prefixIcon: Icon(Icons.search),
              hintText: 'Filter',
              border: OutlineInputBorder(),
            ),
          ),
        ),
      ],
    ),
  );
}

/// The most useful numbers of the recording.
class _Numbers extends StatelessWidget {
  const _Numbers(this.inspector);

  final Inspector inspector;

  @override
  Widget build(BuildContext context) {
    final summary = DataSummary.of(inspector.events);
    final share = summary.savedShare;
    final limits = inspector.parts
        .where((part) => part.name == 'limits')
        .expand((part) => part.items)
        .length;
    String spread(Spread spread) => spread.count == 0
        ? '–'
        : '${durationText(spread.median)} · ${durationText(spread.p95)}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Wrap(
        spacing: 24,
        runSpacing: 8,
        children: [
          _Number('From memory', '${summary.served}'),
          _Number('Shared', '${summary.joined}'),
          _Number('Reads sent', '${summary.sent}'),
          _Number(
            'Saved (estimate)',
            share == null ? '–' : '${(share * 100).round()}%',
          ),
          _Number('First load, median · p95', spread(summary.firstLoads)),
          _Number('Refresh, median · p95', spread(summary.refreshes)),
          _Number('Evicted', '${summary.count(DataEventKind.evicted)}'),
          if (limits > 0) _Number('Slowed-down groups', '$limits'),
          if (inspector.dropped > 0)
            _Number('Events dropped', '${inspector.dropped}'),
        ],
      ),
    );
  }
}

class _Number extends StatelessWidget {
  const _Number(this.title, this.value);

  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(value, style: theme.textTheme.titleMedium),
      ],
    );
  }
}
