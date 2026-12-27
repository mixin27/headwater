import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/model.dart';
import 'package:material_ui/material_ui.dart';

import 'requests.dart';
import 'words.dart';

class Nothing extends StatelessWidget {
  const Nothing(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Center(child: Text(text));
}

/// What one part of the client holds.
class PartTable extends StatelessWidget {
  const PartTable(this.part, {required this.filter, super.key});

  final Inspection part;
  final String filter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final columns = {for (final item in part.items) ...item.keys}.toList();
    final rows = [
      for (final item in part.items)
        if (item.entries.any(
          (entry) =>
              valueText(entry.key, entry.value).toLowerCase().contains(filter),
        ))
          item,
    ];
    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              for (final MapEntry(key: name, :value) in part.facts.entries)
                Text('${heading(name)}: ${valueText(name, value)}'),
            ],
          ),
          const SizedBox(height: 8),
          if (rows.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowHeight: 32,
                dataRowMinHeight: 26,
                dataRowMaxHeight: 26,
                columnSpacing: 24,
                horizontalMargin: 0,
                headingTextStyle: theme.textTheme.labelMedium,
                columns: [
                  for (final name in columns)
                    DataColumn(
                      label: Text(heading(name)),
                      numeric: rows.every(
                        (row) => row[name] == null || row[name] is num,
                      ),
                    ),
                ],
                rows: [
                  for (final row in rows)
                    DataRow(
                      cells: [
                        for (final name in columns)
                          DataCell(Text(valueText(name, row[name]))),
                      ],
                    ),
                ],
              ),
            )
          else
            Text(part.items.isEmpty ? 'Nothing here.' : 'Nothing matches.'),
        ],
      ),
    );
  }
}

/// Every event, newest first.
class EventList extends StatelessWidget {
  const EventList(this.events, {required this.filter, super.key});

  final List<RecordedEvent> events;
  final String filter;

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final RecordedEvent(:event) in events.reversed)
        if ('${event.label ?? ''} ${eventText(event)}'.toLowerCase().contains(
          filter,
        ))
          event,
    ];
    if (shown.isEmpty) return const Nothing('No events yet.');
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemExtent: 24,
      itemCount: shown.length,
      itemBuilder: (context, index) {
        final event = shown[index];
        return Row(
          children: [
            SizedBox(width: 110, child: Text(durationText(event.timestamp))),
            SizedBox(
              width: 160,
              child: Text(
                event.label ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Expanded(
              child: Text(
                eventText(event),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        );
      },
    );
  }
}
