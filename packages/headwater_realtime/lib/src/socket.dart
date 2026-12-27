import 'dart:async';

import 'package:headwater/headwater.dart';

/// An open connection that carries messages in both directions, such as a
/// WebSocket.
final class LiveChannel {
  /// Creates a channel.
  const LiveChannel({
    required this.messages,
    required this.send,
    required this.close,
  });

  /// What the server sends. It ends when the connection does.
  final Stream<Object?> messages;

  /// Sends a message to the server.
  final void Function(Object? message) send;

  /// Closes the connection.
  final FutureOr<void> Function() close;
}

/// A message from the server, after reading it.
final class LiveFrame {
  /// A message for the topic called [topic].
  const LiveFrame(String this.topic, this.signal);

  /// A message for every topic, such as a sign that the connection is alive.
  const LiveFrame.toAll(this.signal) : topic = null;

  /// Which topic the message is for.
  final String? topic;

  /// What it says. The data of an event is decoded later, by the topic.
  final LiveSignal<Object?> signal;
}

/// One connection that several topics share.
///
/// It connects when the first topic needs it and closes after the last one.
/// It works with any WebSocket package, because you make the connection:
///
/// ```dart
/// final socket = LiveSocket(
///   connect: (scope) async {
///     final channel = WebSocketChannel.connect(url);
///     await channel.ready;
///     return LiveChannel(
///       messages: channel.stream,
///       send: channel.sink.add,
///       close: channel.sink.close,
///     );
///   },
///   subscribe: (topic, after) => jsonEncode({'join': topic, 'after': after}),
///   unsubscribe: (topic) => jsonEncode({'leave': topic}),
///   read: (message) => readFrame(jsonDecode(message as String)),
/// );
/// final prices = socket.topic('prices', decode: Price.fromJson);
/// ```
final class LiveSocket {
  /// Creates a socket. Nothing is connected yet.
  LiveSocket({
    required this.connect,
    required this.subscribe,
    required this.unsubscribe,
    required this.read,
    this.canResume = false,
    this.idleTimeout,
    this.ping,
    this.reconnectDelay = const Duration(milliseconds: 500),
    this.maxReconnectDelay = const Duration(seconds: 30),
    Clock? clock,
  }) : _clock = clock ?? SystemClock() {
    final idle = idleTimeout;
    if (idle != null && idle <= Duration.zero ||
        reconnectDelay <= Duration.zero ||
        maxReconnectDelay < reconnectDelay) {
      throw const ConfigurationFailure(
        'The times of a LiveSocket must be longer than zero, and '
        'maxReconnectDelay not shorter than reconnectDelay.',
      );
    }
  }

  /// Makes the connection. It is called for each new one, so get the current
  /// credentials for the scope in here.
  final Future<LiveChannel> Function(DataScope scope) connect;

  /// Returns the message that joins a topic. `after` is the position of the last
  /// event that was received.
  final Object? Function(String topic, int? after) subscribe;

  /// Returns the message that leaves a topic.
  final Object? Function(String topic) unsubscribe;

  /// Reads a message, or returns `null` to ignore it. If it throws, the
  /// connection is closed and made again, because a message may be missing.
  final LiveFrame? Function(Object? message) read;

  /// Whether the server repeats the events after the position in [subscribe].
  final bool canResume;

  /// How long nothing may arrive before the connection counts as lost.
  final Duration? idleTimeout;

  /// Returns a message that makes the server answer. It is sent after half of
  /// [idleTimeout] without a message.
  final Object? Function()? ping;

  /// The shortest time between two connections. It doubles while they fail.
  final Duration reconnectDelay;

  /// The longest time between two connections.
  final Duration maxReconnectDelay;

  final Clock _clock;
  final Map<DataScope, _Wire> _wires = {};
  final Map<DataScope, (int failures, Duration at)> _failed = {};

  /// How many connections are open or being made.
  int get connections => _wires.length;

  /// Returns the topic called [name] as a source.
  ///
  /// [decode] reads the data of an event. If it throws, the topic connects
  /// again, because the event is missing.
  LiveSource<E> topic<E>(
    String name, {
    required E Function(Object? data) decode,
  }) => LiveSource.from(
    (request) => _open(name, decode, request),
    canResume: canResume,
  );

  Stream<LiveSignal<E>> _open<E>(
    String name,
    E Function(Object? data) decode,
    LiveRequest request,
  ) {
    late final StreamController<LiveSignal<E>> controller;
    late final _Wire wire;
    late final _Member member;
    controller = StreamController(
      onListen: () {
        member = _Member(
          name,
          request.after,
          (signal) => controller.add(_decode(signal, decode)),
          (error, stack) {
            if (controller.isClosed) return;
            controller.addError(error, stack);
            unawaited(controller.close());
          },
        );
        wire = _wires[request.scope] ??= _Wire(this, request.scope);
        wire.join(member);
      },
      onCancel: () => wire.leave(member),
    );
    return controller.stream;
  }

  static LiveSignal<E> _decode<E>(
    LiveSignal<Object?> signal,
    E Function(Object? data) decode,
  ) => switch (signal) {
    LiveReady(:final position, :final resumed, :final epoch) => LiveReady(
      position: position,
      resumed: resumed,
      epoch: epoch,
    ),
    LiveHeartbeat(:final position) => LiveHeartbeat(position: position),
    LiveEvent(:final data) => LiveEvent(
      decode(data),
      id: signal.id,
      position: signal.position,
      first: signal.first,
      size: signal.size,
    ),
  };

  /// How long the next connection has to wait, so that many topics together do
  /// not connect more often than one.
  Duration _waitFor(DataScope scope) {
    final failed = _failed[scope];
    if (failed == null) return Duration.zero;
    final (failures, at) = failed;
    var delay = reconnectDelay;
    for (var i = 1; i < failures && delay < maxReconnectDelay; i++) {
      delay *= 2;
    }
    if (delay > maxReconnectDelay) delay = maxReconnectDelay;
    final wait = at + delay - _clock.elapsed();
    return wait.isNegative ? Duration.zero : wait;
  }
}

/// A topic on a [_Wire].
final class _Member {
  _Member(this.name, this.after, this.onSignal, this.onLost);

  final String name;
  final int? after;
  final void Function(LiveSignal<Object?> signal) onSignal;
  final void Function(Object error, StackTrace stack) onLost;
}

/// The connection for one scope.
final class _Wire {
  _Wire(this.socket, this.scope) {
    final wait = socket._waitFor(scope);
    if (wait == Duration.zero) {
      unawaited(_connect());
    } else {
      _timer = socket._clock.schedule(wait, () => unawaited(_connect()));
    }
  }

  final LiveSocket socket;
  final DataScope scope;
  final Map<String, _Member> _members = {};
  LiveChannel? _channel;
  StreamSubscription<Object?>? _subscription;
  Timer? _timer;
  Duration _lastSeen = Duration.zero;
  bool _isClosed = false;

  Future<void> _connect() async {
    final LiveChannel channel;
    try {
      channel = await socket.connect(scope);
    } on Object catch (error, stack) {
      return _fail(error, stack);
    }
    if (_isClosed) return _close(channel);
    _channel = channel;
    _lastSeen = socket._clock.elapsed();
    _subscription = channel.messages.listen(
      _onMessage,
      onError: _fail,
      onDone: () => _fail(
        const TransportFailure(TransportProblem.interrupted),
        StackTrace.current,
      ),
    );
    _watchIdle();
    for (final member in _members.values.toList()) {
      _send(socket.subscribe(member.name, member.after));
    }
  }

  void join(_Member member) {
    final previous = _members[member.name];
    if (previous != null) {
      member.onLost(
        const ConfigurationFailure(
          'Two topics with different keys use the same name on a LiveSocket.',
        ),
        StackTrace.current,
      );
      return;
    }
    _members[member.name] = member;
    if (_channel != null) _send(socket.subscribe(member.name, member.after));
  }

  void leave(_Member member) {
    if (!identical(_members[member.name], member)) return;
    _members.remove(member.name);
    if (_isClosed) return;
    if (_members.isEmpty) return _shut();
    if (_channel != null) _send(socket.unsubscribe(member.name));
  }

  void _send(Object? message) {
    final channel = _channel;
    if (channel == null) return;
    try {
      channel.send(message);
    } on Object catch (error, stack) {
      _fail(error, stack);
    }
  }

  void _onMessage(Object? message) {
    if (_isClosed) return;
    _lastSeen = socket._clock.elapsed();
    try {
      final frame = socket.read(message);
      if (frame == null) return;
      socket._failed.remove(scope);
      final topic = frame.topic;
      if (topic != null) {
        final member = _members[topic];
        if (member != null) _deliver(member, frame.signal);
      } else {
        for (final member in _members.values.toList()) {
          _deliver(member, frame.signal);
        }
      }
    } on Object catch (error, stack) {
      _fail(DataFormatFailure(cause: error), stack);
    }
  }

  /// A topic that cannot read its event does not affect the others.
  void _deliver(_Member member, LiveSignal<Object?> signal) {
    try {
      member.onSignal(signal);
    } on Object catch (error, stack) {
      leave(member);
      member.onLost(DataFormatFailure(cause: error), stack);
    }
  }

  void _watchIdle() {
    final limit = socket.idleTimeout;
    if (limit == null) return;
    final ping = socket.ping;
    final idle = socket._clock.elapsed() - _lastSeen;
    if (idle >= limit) {
      _fail(
        const TransportFailure(TransportProblem.timeout),
        StackTrace.current,
      );
      return;
    }
    if (ping != null && idle >= limit ~/ 2) _send(ping());
    if (_isClosed) return;
    final next = ping != null && idle < limit ~/ 2 ? limit ~/ 2 : limit;
    _timer = socket._clock.schedule(next - idle, _watchIdle);
  }

  void _fail(Object error, StackTrace stack) {
    if (_isClosed) return;
    final (failures, _) = socket._failed[scope] ?? (0, Duration.zero);
    socket._failed[scope] = (failures + 1, socket._clock.elapsed());
    final members = _members.values.toList();
    _shut();
    for (final member in members) {
      member.onLost(error, stack);
    }
  }

  void _shut() {
    _isClosed = true;
    _timer?.cancel();
    _members.clear();
    if (identical(socket._wires[scope], this)) socket._wires.remove(scope);
    unawaited(_subscription?.cancel().then((_) {}, onError: (_) {}));
    final channel = _channel;
    _channel = null;
    if (channel != null) _close(channel);
  }

  void _close(LiveChannel channel) {
    unawaited(Future.microtask(channel.close).then((_) {}, onError: (_) {}));
  }
}
