import 'dart:async';

import 'package:headwater/headwater.dart';

/// The answer to one question for new events.
final class LivePoll<E> {
  /// Creates an answer.
  const LivePoll(this.events, {this.position});

  /// The events after [LiveRequest.after], oldest first. For the first
  /// question, where that is `null`, leave them out.
  final List<LiveEvent<E>> events;

  /// The position of the newest event on the server.
  final int? position;
}

/// Asks a server for new events again and again, for servers that cannot send
/// them on their own.
///
/// [poll] gets the position of the last event and returns what came after it.
/// [interval] is the time from an answer to the next question.
LiveSource<E> pollingSource<E>({
  required Duration interval,
  required Future<LivePoll<E>> Function(LiveRequest request) poll,
  Clock? clock,
}) {
  if (interval <= Duration.zero) {
    throw const ConfigurationFailure('interval must be longer than zero.');
  }
  final time = clock ?? SystemClock();
  return LiveSource.from(
    (request) => _poll(interval, poll, request, time),
    canResume: true,
    canPause: true,
  );
}

Stream<LiveSignal<E>> _poll<E>(
  Duration interval,
  Future<LivePoll<E>> Function(LiveRequest request) poll,
  LiveRequest request,
  Clock clock,
) {
  late final StreamController<LiveSignal<E>> controller;
  Timer? timer;
  var after = request.after;
  var isReady = false;
  var isWaiting = false;

  Future<void> ask() async {
    isWaiting = false;
    final LivePoll<E> answer;
    try {
      answer = await poll(LiveRequest(scope: request.scope, after: after));
    } on Object catch (error, stack) {
      if (controller.isClosed || !controller.hasListener) return;
      controller.addError(error, stack);
      unawaited(controller.close());
      return;
    }
    if (!controller.hasListener) return;
    final position = answer.position;
    if (isReady) {
      controller.add(LiveHeartbeat(position: after == null ? null : position));
    } else {
      isReady = true;
      controller.add(
        LiveReady(position: position, resumed: request.after != null),
      );
    }
    answer.events.forEach(controller.add);
    after = answer.events.lastOrNull?.position ?? after ?? position;
    void next() => timer = clock.schedule(interval, () => unawaited(ask()));
    controller.isPaused ? isWaiting = true : next();
  }

  controller = StreamController(
    onListen: () => unawaited(ask()),
    onResume: () {
      if (isWaiting) unawaited(ask());
    },
    onCancel: () => timer?.cancel(),
  );
  return controller.stream;
}
