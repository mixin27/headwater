import 'package:headwater_core/headwater_core.dart';

/// Keeps every event it receives.
final class RecordingObserver implements DataObserver {
  /// The events so far, in order.
  final List<DataEvent> events = [];

  /// What happened, without the details.
  List<DataEventKind> get kinds => [for (final event in events) event.kind];

  /// How many events of [kind] there were.
  int count(DataEventKind kind) => kinds.where((k) => k == kind).length;

  @override
  void onEvent(DataEvent event) => events.add(event);
}
