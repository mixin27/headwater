import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_realtime/headwater_realtime.dart';

import 'client_scope.dart';
import 'off_screen.dart';

/// Follows a live topic and builds from its current state.
///
/// ```dart
/// LiveBuilder(
///   topic: orderBook,
///   builder: (context, state) {
///     final book = state.valueOrNull;
///     if (book == null) return const LoadingView();
///     return OrderBookTable(book, isOutdated: !state.isCurrent);
///   },
/// );
/// ```
///
/// Create topics once, outside of `build`.
///
/// While the widget is off screen or the app is hidden it does not rebuild, but
/// the topic goes on. After [DataClient.changeScope] it shows no old data and
/// follows the topic for the new scope.
class LiveBuilder<S> extends StatelessWidget {
  /// Creates a widget that follows [topic].
  const LiveBuilder({
    required this.topic,
    required this.builder,
    this.hub,
    super.key,
  });

  /// What to follow.
  final LiveTopic<S, Object?> topic;

  /// Builds from a state.
  final Widget Function(BuildContext context, LiveState<S> state) builder;

  /// The hub to use instead of the one from [DataClientScope.liveOf].
  final LiveHub? hub;

  @override
  Widget build(BuildContext context) => LiveSelector<S, _Whole<S>>(
    topic: topic,
    select: _Whole.new,
    builder: (context, whole) => builder(context, whole.state),
    hub: hub,
  );
}

/// Compares everything that a widget can show.
final class _Whole<S> {
  const _Whole(this.state);

  final LiveState<S> state;

  @override
  bool operator ==(Object other) =>
      other is _Whole<S> &&
      other.state.revision == state.revision &&
      other.state.status == state.status &&
      other.state.failure == state.failure &&
      other.state.position == state.position;

  @override
  int get hashCode =>
      Object.hash(state.revision, state.status, state.failure, state.position);
}

/// Follows a live topic and rebuilds only when the selected part changes.
///
/// ```dart
/// LiveSelector(
///   topic: prices,
///   select: (state) => state.valueOrNull?[product.id],
///   builder: (context, price) => PriceTag(price),
/// );
/// ```
///
/// Parts are compared with `==`. Lists and maps are equal only if they are the
/// same object, so select something smaller.
class LiveSelector<S, P> extends StatefulWidget {
  /// Creates a widget that follows part of [topic].
  const LiveSelector({
    required this.topic,
    required this.select,
    required this.builder,
    this.hub,
    super.key,
  });

  /// What to follow.
  final LiveTopic<S, Object?> topic;

  /// Picks the part of a state that matters here.
  final P Function(LiveState<S> state) select;

  /// Builds from the selected part.
  final Widget Function(BuildContext context, P selected) builder;

  /// The hub to use instead of the one from [DataClientScope.liveOf].
  final LiveHub? hub;

  @override
  State<LiveSelector<S, P>> createState() => _LiveSelectorState<S, P>();
}

class _LiveSelectorState<S, P> extends State<LiveSelector<S, P>>
    with PausesOffScreen {
  LiveHub? _hub;
  StreamSubscription<LiveState<S>>? _subscription;
  LiveState<S> _state = const LiveState.empty();
  late P _selected;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _useHub();
    followVisibility();
  }

  @override
  void didUpdateWidget(LiveSelector<S, P> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _useHub(isOther: widget.topic.key != oldWidget.topic.key);
  }

  void _useHub({bool isOther = false}) {
    final hub = widget.hub ?? DataClientScope.liveOf(context);
    if (identical(hub, _hub) && !isOther) return;
    _hub = hub;
    _listen();
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  void _listen() {
    final previous = _subscription;
    final hub = _hub!;
    final subscription = hub.watch(widget.topic).listen(null);
    _subscription = subscription;
    subscription
      ..onData(_show)
      ..onError((Object error) {
        _show(LiveState.empty(failure: error is DataFailure ? error : null));
      })
      ..onDone(() {
        if (identical(_subscription, subscription)) _onEnded();
      });
    if (isPaused) subscription.pause();
    _state = _current();
    // Only now, so that a connection both topics need stays open.
    unawaited(previous?.cancel());
  }

  /// What the first frame shows. The stream delivers only after it.
  LiveState<S> _current() {
    try {
      return _hub!.peek(widget.topic);
    } on DataFailure catch (failure) {
      return LiveState.empty(failure: failure);
    }
  }

  void _onEnded() {
    // The stream ends when the scope changes. Anything else would only fail
    // again.
    if (_state.failure is! ScopeChangedFailure || _hub!.client.isClosed) return;
    _listen();
    _show(_state);
  }

  void _show(LiveState<S> state) {
    if (!mounted) return;
    _state = state;
    if (widget.select(state) != _selected) setState(() {});
  }

  @override
  void onPausedChanged() {
    if (isPaused) {
      _subscription?.pause();
    } else {
      // After a change of scope this is empty, and the old stream ends.
      _state = _current();
      _subscription?.resume();
    }
  }

  @override
  Widget build(BuildContext context) {
    _selected = widget.select(_state);
    return widget.builder(context, _selected);
  }
}
