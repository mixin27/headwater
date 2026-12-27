import 'package:headwater/headwater.dart';
import 'package:meta/meta.dart';

/// A [DataEvent] with its place in the recording.
@immutable
final class RecordedEvent {
  /// Creates a recorded event.
  const RecordedEvent(this.sequence, this.event);

  /// Reads what [toJson] wrote. Returns `null` for anything else, such as a
  /// kind that this version does not know.
  static RecordedEvent? tryParse(Object? json) {
    if (json is! Map) return null;
    final kind = DataEventKind.values.asNameMap()[json['kind']];
    final sequence = json['seq'];
    final at = json['at'];
    if (kind == null || sequence is! int || at is! int) return null;
    int? number(String name) => switch (json[name]) {
      final int value => value,
      _ => null,
    };
    String? text(String name) => switch (json[name]) {
      final String value => value,
      _ => null,
    };
    final duration = number('took');
    return RecordedEvent(
      sequence,
      DataEvent(
        kind: kind,
        timestamp: Duration(microseconds: at),
        label: text('label'),
        duration: duration == null ? null : Duration(microseconds: duration),
        trace: number('trace'),
        parent: number('parent'),
        query: number('query'),
        cause: DataCause.values.asNameMap()[json['cause']],
        attempt: number('attempt'),
        reason: text('reason'),
        count: number('count'),
      ),
    );
  }

  /// Counts the events of a recording, starting with 1.
  final int sequence;

  /// What happened.
  final DataEvent event;

  /// Returns values that can be encoded as JSON. Times are in microseconds.
  Map<String, Object> toJson() => {
    'seq': sequence,
    'at': event.timestamp.inMicroseconds,
    'kind': event.kind.name,
    'label': ?event.label,
    'took': ?event.duration?.inMicroseconds,
    'trace': ?event.trace,
    'parent': ?event.parent,
    'query': ?event.query,
    'cause': ?event.cause?.name,
    'attempt': ?event.attempt,
    'reason': ?event.reason,
    'count': ?event.count,
  };
}
