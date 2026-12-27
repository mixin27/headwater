import 'dart:collection';

import 'package:headwater/headwater.dart';

import 'recorded_event.dart';
import 'report.dart';

/// Keeps the last events of a client in memory.
///
/// It records nothing until [start] is called, and it can stop at any time
/// while the client goes on. Nothing leaves the process unless your code sends
/// it.
///
/// ```dart
/// final recorder = DataRecorder(client)..start();
/// // ...
/// print((await recorder.report()).toText());
/// recorder.stop();
/// ```
final class DataRecorder implements DataObserver {
  /// Creates a recorder for [client] that keeps up to [maxEvents] events.
  ///
  /// With a [sampling] below 1, only this share of requests is recorded, but
  /// each of them completely. Use it to keep the recorder on in production.
  DataRecorder(this.client, {this.maxEvents = 2000, this.sampling = 1}) {
    if (maxEvents < 1 || !(sampling > 0 && sampling <= 1)) {
      throw const ConfigurationFailure(
        'maxEvents must be at least 1, and sampling above 0 and at most 1.',
      );
    }
  }

  /// The client that is observed.
  final DataClient client;

  /// How many events are kept. Older ones are dropped and counted.
  final int maxEvents;

  /// The share of requests that is recorded.
  final double sampling;

  final Queue<RecordedEvent> _events = Queue();
  int _sequence = 0;
  int _dropped = 0;
  int _skipped = 0;
  bool _isRecording = false;

  /// Whether events are recorded now.
  bool get isRecording => _isRecording;

  /// The events, oldest first.
  List<RecordedEvent> get events => List.unmodifiable(_events);

  /// How many events were removed because there were too many.
  int get dropped => _dropped;

  /// How many events were not recorded because of [sampling].
  int get skipped => _skipped;

  /// The number of the last event, also after it was removed.
  int get lastSequence => _sequence;

  /// Starts recording. Events that are there already stay.
  void start() {
    if (_isRecording) return;
    _isRecording = true;
    client.addObserver(this);
  }

  /// Stops recording. The events stay until [clear].
  void stop() {
    _isRecording = false;
    client.removeObserver(this);
  }

  /// Removes all events and starts counting dropped ones again.
  void clear() {
    _events.clear();
    _dropped = 0;
    _skipped = 0;
  }

  /// Returns the events after number [sequence], at most [limit].
  Iterable<RecordedEvent> after(int sequence, {int limit = 200}) {
    final first = _events.isEmpty ? 0 : _events.first.sequence;
    final skip = sequence - first + 1;
    return _events.skip(skip < 0 ? 0 : skip).take(limit);
  }

  /// Returns the events together with the state of the client.
  Future<DataReport> report() async => DataReport(
    parts: await client.inspect(),
    events: events,
    dropped: dropped,
    skipped: skipped,
  );

  /// Used by the client.
  @override
  void onEvent(DataEvent event) {
    if (!_isRecording) return;
    if (!_isSampled(event.trace ?? event.query)) {
      _skipped++;
      return;
    }
    _events.add(RecordedEvent(++_sequence, event));
    if (_events.length > maxEvents) {
      _events.removeFirst();
      _dropped++;
    }
  }

  /// Decides by number, so that all events of a request get the same answer.
  bool _isSampled(int? number) =>
      sampling == 1 ||
      number == null ||
      // Spreads neighbors evenly over the range from 0 to 1.
      (number * 0.6180339887498949) % 1 < sampling;
}
