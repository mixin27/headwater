import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/model.dart';

/// Why a request was needed, as a short answer.
String causeText(DataCause cause) => switch (cause) {
  DataCause.missing => 'no data yet',
  DataCause.stale => 'data was old',
  DataCause.invalidated => 'marked out of date',
  DataCause.expired => 'reached maximum age',
  DataCause.requested => 'read asked for current data',
  DataCause.uncached => 'never cached',
  DataCause.prefetch => 'loaded ahead of time',
  DataCause.poll => 'polling',
  DataCause.reconnected => 'app or connection came back',
  DataCause.recordsChanged => 'shared record changed meanwhile',
};

/// What became of a request.
enum Result {
  running('Running'),
  done('Done'),
  cancelled('Cancelled'),
  failed('Failed'),
  unknown('Unknown outcome');

  const Result(this.text);

  final String text;
}

Result resultOf(DataTrace trace) => switch (trace.end?.kind) {
  null => Result.running,
  DataEventKind.fetchSucceeded ||
  DataEventKind.mutationConfirmed ||
  DataEventKind.syncConfirmed => Result.done,
  DataEventKind.fetchCancelled ||
  DataEventKind.mutationCancelled => Result.cancelled,
  DataEventKind.mutationUncertain => Result.unknown,
  _ => Result.failed,
};

String nameOf(DataTrace trace) =>
    trace.label ?? (trace.query == null ? 'unnamed' : 'query ${trace.query}');

/// `fetchRetryScheduled` becomes `Fetch retry scheduled`. It also fits the names
/// in an [Inspection], such as `oldestWaitingMs`.
String words(String name) {
  final spaced = name.replaceAllMapped(
    RegExp('[A-Z]'),
    (match) => ' ${match[0]!.toLowerCase()}',
  );
  return spaced[0].toUpperCase() + spaced.substring(1);
}

String durationText(Duration? duration) {
  if (duration == null) return '–';
  final ms = duration.inMicroseconds / 1000;
  if (ms < 1) return '${ms.toStringAsFixed(2)} ms';
  if (ms < 1000) return '${ms.toStringAsFixed(ms < 10 ? 1 : 0)} ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)} s';
  if (duration.inHours < 1) {
    return '${duration.inMinutes} min ${duration.inSeconds % 60} s';
  }
  return duration.inHours < 48
      ? '${duration.inHours} h ${duration.inMinutes % 60} min'
      : '${duration.inDays} days';
}

/// The heading for the value called [name], without its unit.
String heading(String name) =>
    words(name.endsWith('Ms') ? name.substring(0, name.length - 2) : name);

String valueText(String name, Object? value) => switch (value) {
  null => '',
  true => 'yes',
  false => 'no',
  final int ms when name.endsWith('Ms') => durationText(
    Duration(milliseconds: ms),
  ),
  _ => '$value',
};
