import 'dart:async';

import 'package:meta/meta.dart';

import 'scope.dart';

/// A server that sends changes as they happen.
///
/// Implement this for a protocol, or use [LiveSource.from] for a stream.
abstract interface class LiveSource<E> {
  /// Creates a source from a function that opens a stream. See [open].
  const factory LiveSource.from(
    Stream<LiveSignal<E>> Function(LiveRequest request) open, {
    bool canResume,
    bool canPause,
  }) = _FunctionSource<E>;

  /// Whether the source can send the events after [LiveRequest.after] again.
  bool get canResume;

  /// Whether pausing the stream makes the server or the network wait. Leave it
  /// `false` if a paused stream would only collect events in memory.
  bool get canPause;

  /// Starts to send events.
  ///
  /// The stream sends [LiveReady] once the server is sure to pass on every
  /// later event, and then the events. An error or the end of the stream means
  /// that the connection was lost, and this is called again after a while. So
  /// get the credentials in here each time. Cancelling must close everything
  /// that was opened.
  Stream<LiveSignal<E>> open(LiveRequest request);
}

final class _FunctionSource<E> implements LiveSource<E> {
  const _FunctionSource(
    this._open, {
    this.canResume = false,
    this.canPause = false,
  });

  final Stream<LiveSignal<E>> Function(LiveRequest request) _open;

  @override
  final bool canResume;

  @override
  final bool canPause;

  @override
  Stream<LiveSignal<E>> open(LiveRequest request) => _open(request);
}

/// What to subscribe to.
final class LiveRequest {
  /// Creates a request.
  const LiveRequest({required this.scope, this.after});

  /// Who asks. Use the credentials that match it.
  final DataScope scope;

  /// The position of the last event that was received, or `null` for the first
  /// connection. A source that can resume starts after it.
  final int? after;
}

/// Something that arrives from a [LiveSource].
@immutable
sealed class LiveSignal<E> {
  const LiveSignal();
}

/// The subscription is active. Every event from now on will be sent.
final class LiveReady<E> extends LiveSignal<E> {
  /// Creates the signal.
  const LiveReady({this.position, this.resumed = false, this.epoch});

  /// The position of the newest event on the server, if it says so.
  final int? position;

  /// Whether every event after [LiveRequest.after] will be sent first.
  final bool resumed;

  /// Identifies the numbering, if the server can start to count again, for
  /// example after a restart. Positions of different epochs are not compared.
  final Object? epoch;
}

/// The connection is alive although nothing changed.
final class LiveHeartbeat<E> extends LiveSignal<E> {
  /// Creates the signal.
  const LiveHeartbeat({this.position});

  /// The position of the newest event on the server, if it says so. It shows
  /// that an event is missing even if no other one follows.
  final int? position;
}

/// One change, or several that the server combined.
final class LiveEvent<E> extends LiveSignal<E> {
  /// Creates an event.
  ///
  /// [position] must grow by one with every event of the topic. Never make one
  /// up, for example from a time. For combined events give the position of the
  /// [first] one too.
  const LiveEvent(
    this.data, {
    this.id,
    this.position,
    int? first,
    this.size = 0,
  }) : first = first ?? position;

  /// What the server sent.
  final E data;

  /// Identifies the thing whose newest value this is, or the event itself if
  /// every event counts.
  final Object? id;

  /// The number of the event, or of the last one if several were combined.
  /// Without it nobody can tell whether events are missing.
  final int? position;

  /// The number of the first event that this one contains.
  final int? first;

  /// About how many bytes this takes in memory, to limit what is waiting.
  final int size;

  /// Leaves the data out, because it can be private.
  @override
  String toString() => 'LiveEvent(${position ?? 'no position'})';
}
