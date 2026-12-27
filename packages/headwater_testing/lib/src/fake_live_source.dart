import 'dart:async';

import 'package:headwater_core/headwater_core.dart';

/// One connection to a [FakeLiveSource].
final class FakeLiveConnection<E> {
  FakeLiveConnection._(this.request);

  /// What the topic asked for.
  final LiveRequest request;

  final StreamController<LiveSignal<E>> _controller = StreamController(
    sync: true,
  );
  bool _isCancelled = false;

  /// Whether the topic still listens.
  bool get isOpen => !_isCancelled && !_controller.isClosed;

  /// Whether the topic asked the source to wait.
  bool get isPaused => _controller.isPaused;

  /// Sends [signal] as this connection, even after the topic left it, like a
  /// message that was still on its way.
  void send(LiveSignal<E> signal) {
    if (!_controller.isClosed) _controller.add(signal);
  }

  /// Confirms the subscription.
  void ready({int? position, bool resumed = false, Object? epoch}) =>
      send(LiveReady(position: position, resumed: resumed, epoch: epoch));

  /// Breaks the connection.
  void drop([
    Object error = const TransportFailure(TransportProblem.interrupted),
  ]) {
    if (_controller.isClosed) return;
    _controller.addError(error);
    unawaited(_controller.close());
  }
}

/// A live source that sends only what the test tells it to.
///
/// ```dart
/// final source = FakeLiveSource<int>();
/// live.watch(topic(source)).listen(states.add);
/// await settle();
/// source.last.ready();
/// source.last.send(const LiveEvent(5, position: 1));
/// ```
final class FakeLiveSource<E> implements LiveSource<E> {
  /// Creates a source.
  FakeLiveSource({this.canResume = false, this.canPause = false});

  @override
  final bool canResume;

  @override
  final bool canPause;

  /// Every connection so far, in order.
  final List<FakeLiveConnection<E>> connections = [];

  /// The newest connection.
  FakeLiveConnection<E> get last => connections.last;

  /// How many connections are open.
  int get openConnections =>
      connections.where((connection) => connection.isOpen).length;

  @override
  Stream<LiveSignal<E>> open(LiveRequest request) {
    final connection = FakeLiveConnection<E>._(request);
    connection._controller.onCancel = () => connection._isCancelled = true;
    connections.add(connection);
    return connection._controller.stream;
  }
}
