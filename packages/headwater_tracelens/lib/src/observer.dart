import 'package:headwater_core/headwater_core.dart';
import 'package:tracelens/tracelens.dart';

/// Turns the events of a client into spans.
///
/// Each read and write is one span, from the moment it is needed until it ends.
/// Reads that another one needed are inside of it. If your code reads within
/// [TraceLens.trace], the span belongs to yours. Everything else is a single
/// point in time.
///
/// TraceLens records nothing in release builds, and then this does nothing.
final class TraceLensObserver implements DataObserver {
  /// Sends events to [lens].
  ///
  /// Reads that were answered from memory are left out, because there can be
  /// thousands and TraceLens keeps a limited number of events. Set [cacheHits]
  /// to see them.
  TraceLensObserver(this.lens, {this.cacheHits = false});

  /// Where the spans go.
  final TraceLens lens;

  /// Whether reads from memory are shown.
  final bool cacheHits;

  /// Spans that have not ended. TraceLens limits how many there can be.
  final Map<int, SpanToken> _open = {};

  @override
  void onEvent(DataEvent event) {
    if (!lens.isEnabled) {
      _open.clear();
      return;
    }
    switch (event.kind) {
      case DataEventKind.fetchStarted:
        _begin(event, 'headwater.read');
      case DataEventKind.mutationStarted:
        _begin(event, 'headwater.write');
      case DataEventKind.fetchSucceeded || DataEventKind.mutationConfirmed:
        _end(event, Outcome.ok);
      case DataEventKind.fetchCancelled || DataEventKind.mutationCancelled:
        _end(event, Outcome.cancelled);
      case DataEventKind.fetchFailed ||
          DataEventKind.mutationRejected ||
          DataEventKind.mutationUncertain:
        _end(event, Outcome.error);
      case DataEventKind.cacheHit when !cacheHits:
        break;
      default:
        lens.instant(
          'headwater.${event.kind.name}',
          name: event.label,
          parent: _open[event.trace],
          attrs: _details(event),
        );
    }
  }

  void _begin(DataEvent event, String kind) {
    final trace = event.trace;
    final span = lens.begin(
      kind,
      name: event.label,
      parent: _open[event.parent],
      attrs: _details(event),
    );
    if (trace != null && span != null) _open[trace] = span;
  }

  void _end(DataEvent event, Outcome outcome) => lens.end(
    _open.remove(event.trace),
    outcome: outcome,
    attrs: _details(event),
  );

  static Map<String, Object?> _details(DataEvent event) => {
    'request': ?event.trace,
    'query': ?event.query,
    'cause': ?event.cause?.name,
    'attempt': ?event.attempt,
    'reason': ?event.reason,
    'count': ?event.count,
    if (event.kind == DataEventKind.fetchSent ||
        event.kind == DataEventKind.mutationSent)
      'waitedMs': ?event.duration?.inMilliseconds,
  };
}
