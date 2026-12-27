import 'dart:convert';

import 'package:headwater/headwater.dart';

import 'recorded_event.dart';
import 'summary.dart';

/// The state of a client and its last events.
///
/// It holds no keys, scopes, values or error text, so you can attach it to a bug
/// report. Labels are in it, so do not put private data in them.
final class DataReport {
  /// Creates a report.
  const DataReport({
    required this.parts,
    required this.events,
    this.dropped = 0,
    this.skipped = 0,
  });

  /// Reads what [toJson] wrote. Anything it does not know is left out.
  factory DataReport.fromJson(Map<String, Object?> json) => DataReport(
    parts: parseParts(json['parts']),
    events: parseEvents(json['events']),
    dropped: switch (json['dropped']) {
      final int n => n,
      _ => 0,
    },
    skipped: switch (json['skipped']) {
      final int n => n,
      _ => 0,
    },
  );

  /// Reads the `parts` of a report.
  static List<Inspection> parseParts(Object? json) => [
    if (json is List)
      for (final part in json)
        if (part case {
          'name': final String name,
          'facts': final Map<Object?, Object?> facts,
          'items': final List<Object?> items,
        })
          Inspection(
            name,
            facts: _facts(facts),
            items: [
              for (final item in items)
                if (item is Map) _facts(item),
            ],
          ),
  ];

  /// Reads the `events` of a report.
  static List<RecordedEvent> parseEvents(Object? json) => [
    if (json is List)
      for (final event in json) ?RecordedEvent.tryParse(event),
  ];

  static Map<String, Object> _facts(Map<Object?, Object?> json) => {
    for (final MapEntry(:key, :value) in json.entries)
      if (key is String && value != null) key: value,
  };

  /// What the client held. See [DataClient.inspect].
  final List<Inspection> parts;

  /// The last events, oldest first.
  final List<RecordedEvent> events;

  /// How many older events were removed.
  final int dropped;

  /// How many events were left out by sampling.
  final int skipped;

  /// Numbers about [events].
  DataSummary get summary => DataSummary.of(events);

  /// Returns values that can be encoded as JSON.
  Map<String, Object> toJson() => {
    'format': 1,
    'parts': partsToJson(parts),
    'dropped': dropped,
    'skipped': skipped,
    'events': [for (final event in events) event.toJson()],
  };

  /// Writes the `parts` of a report.
  static List<Object> partsToJson(List<Inspection> parts) => [
    for (final part in parts)
      {'name': part.name, 'facts': part.facts, 'items': part.items},
  ];

  /// Returns the report as one JSON text.
  String toJsonText() => jsonEncode(toJson());

  /// Returns the report as text for people, with the last [maxEvents] events.
  String toText({int maxEvents = 50}) {
    final out = StringBuffer();
    String list(Map<String, Object?> values) =>
        values.entries.map((e) => '${e.key}: ${e.value}').join(', ');
    for (final part in parts) {
      out.writeln('${part.name}: ${list(part.facts)}'.trimRight());
      for (final item in part.items) {
        out.writeln('  ${list(item)}');
      }
    }
    final numbers = summary;
    final share = numbers.savedShare;
    out.writeln(
      'reads: ${numbers.served} from memory, ${numbers.joined} shared, '
      '${numbers.sent} sent'
      '${share == null ? '' : ', about ${(share * 100).round()}% saved'}',
    );
    for (final (name, spread) in [
      ('first loads', numbers.firstLoads),
      ('refreshes', numbers.refreshes),
      ('waited', numbers.waits),
    ]) {
      if (spread.count == 0) continue;
      out.writeln(
        '$name: ${spread.count}, median ${_ms(spread.median!)}, '
        'p95 ${_ms(spread.p95!)}',
      );
    }
    if (numbers.causes.isNotEmpty) {
      out.writeln(
        'causes: ${list({for (final e in numbers.causes.entries) e.key.name: e.value})}',
      );
    }
    if (numbers.reasons.isNotEmpty) {
      out.writeln('problems: ${list(numbers.reasons)}');
    }
    final hidden = events.length > maxEvents ? events.length - maxEvents : 0;
    out.writeln(
      'events: ${events.length}, dropped: $dropped, skipped: $skipped'
      '${hidden == 0 ? '' : ', not shown: $hidden'}',
    );
    for (final recorded in events.skip(hidden)) {
      final event = recorded.event;
      out.writeln(
        '  ${_ms(event.timestamp).padLeft(12)}  '
        '${event.toString().replaceFirst('DataEvent(', '').replaceFirst(RegExp(r'\)$'), '')}',
      );
    }
    return '$out';
  }

  static String _ms(Duration duration) =>
      '${(duration.inMicroseconds / 1000).toStringAsFixed(1)} ms';
}
