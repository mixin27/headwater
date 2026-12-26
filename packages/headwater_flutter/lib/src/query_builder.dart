import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:headwater/headwater.dart';

import 'client_scope.dart';

/// Watches a query and builds from its current snapshot.
///
/// ```dart
/// QueryBuilder(
///   query: products,
///   builder: (context, snapshot) {
///     if (snapshot.isLoading) return const LoadingView();
///     final items = snapshot.valueOrNull;
///     if (items == null) return const ErrorView();
///     return ProductList(items, isOutdated: snapshot.failure != null);
///   },
/// );
/// ```
///
/// You can create the query in `build`. A new request starts only when its key
/// changes, so put everything that changes the result in the key.
///
/// The widget pauses while the app is hidden or while it is off screen, for
/// example under another route. After [DataClient.changeScope] it shows no old
/// data and loads again for the new scope.
class QueryBuilder<T> extends StatelessWidget {
  /// Creates a widget that watches [query].
  const QueryBuilder({
    required this.query,
    required this.builder,
    this.mode,
    this.pollInterval,
    this.client,
    super.key,
  });

  /// What to watch.
  final DataQuery<T> query;

  /// Builds from a snapshot. It can have a value and a failure at once.
  final Widget Function(BuildContext context, DataSnapshot<T> snapshot) builder;

  /// See [DataClient.watch].
  final ReadMode? mode;

  /// See [DataClient.watch].
  final Duration? pollInterval;

  /// The client to use instead of the one from [DataClientScope].
  final DataClient? client;

  @override
  Widget build(BuildContext context) => QuerySelector<T, DataSnapshot<T>>(
    query: query,
    select: (snapshot) => snapshot,
    builder: builder,
    mode: mode,
    pollInterval: pollInterval,
    client: client,
  );
}

/// Watches a query and rebuilds only when the selected part changes.
///
/// ```dart
/// QuerySelector(
///   query: products,
///   select: (snapshot) => snapshot.valueOrNull?.length ?? 0,
///   builder: (context, count) => Text('$count products'),
/// );
/// ```
///
/// Parts are compared with `==`. Lists and maps are equal only if they are the
/// same object, so select something smaller.
class QuerySelector<T, S> extends StatefulWidget {
  /// Creates a widget that watches part of [query].
  const QuerySelector({
    required this.query,
    required this.select,
    required this.builder,
    this.mode,
    this.pollInterval,
    this.client,
    super.key,
  });

  /// What to watch.
  final DataQuery<T> query;

  /// Picks the part of a snapshot that matters here.
  final S Function(DataSnapshot<T> snapshot) select;

  /// Builds from the selected part.
  final Widget Function(BuildContext context, S selected) builder;

  /// See [DataClient.watch].
  final ReadMode? mode;

  /// See [DataClient.watch].
  final Duration? pollInterval;

  /// The client to use instead of the one from [DataClientScope].
  final DataClient? client;

  @override
  State<QuerySelector<T, S>> createState() => _QuerySelectorState<T, S>();
}

class _QuerySelectorState<T, S> extends State<QuerySelector<T, S>> {
  DataClient? _client;
  DataScope? _scope;
  StreamSubscription<DataSnapshot<T>>? _subscription;
  DataSnapshot<T> _snapshot = const DataSnapshot.empty();
  late S _selected;

  ValueListenable<bool>? _visible;
  bool _onScreen = true;
  bool _paused = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inherited = context
        .dependOnInheritedWidgetOfExactType<InheritedDataClient>();
    if (!identical(_visible, inherited?.visible)) {
      _visible?.removeListener(_onVisibility);
      _visible = inherited?.visible;
      _visible?.addListener(_onVisibility);
    }
    // The replacement does not exist in the oldest Flutter that we support.
    // ignore: deprecated_member_use
    _onScreen = TickerMode.of(context);
    final client = widget.client ?? DataClientScope.of(context);
    if (!identical(client, _client)) {
      _client = client;
      _listen();
    }
    _updatePaused();
  }

  @override
  void didUpdateWidget(QuerySelector<T, S> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final client = widget.client ?? DataClientScope.of(context);
    if (!identical(client, _client) ||
        widget.query.key != oldWidget.query.key ||
        widget.mode != oldWidget.mode ||
        widget.pollInterval != oldWidget.pollInterval) {
      _client = client;
      _listen();
    }
  }

  @override
  void dispose() {
    _visible?.removeListener(_onVisibility);
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  void _listen() {
    final previous = _subscription;
    _subscription = null;
    final client = _client!;
    _scope = client.scope;
    if (client.isClosed) {
      _snapshot = const DataSnapshot.empty(failure: ClosedFailure());
    } else {
      final subscription = client
          .watch(
            widget.query,
            mode: widget.mode,
            pollInterval: widget.pollInterval,
          )
          .listen(null);
      _subscription = subscription;
      subscription
        ..onData(_show)
        ..onError((Object error) {
          _show(
            DataSnapshot.empty(failure: error is DataFailure ? error : null),
          );
        })
        ..onDone(() {
          if (identical(_subscription, subscription)) _onEnded();
        });
      if (_paused) subscription.pause();
      _snapshot = _current(client);
    }
    // Only now, so that data both queries need is not loaded again.
    unawaited(previous?.cancel());
  }

  /// What the first frame shows. The stream delivers only after it.
  DataSnapshot<T> _current(DataClient client) {
    final DataSnapshot<T> current;
    try {
      current = client.peek(widget.query);
    } on DataFailure catch (failure) {
      return DataSnapshot.empty(failure: failure);
    }
    if (!current.hasValue || !_hidesOldValues(client)) return current;
    return DataSnapshot(
      value: Absent<T>(),
      freshness: Freshness.none,
      activity: current.activity,
      failure: current.failure,
    );
  }

  bool _hidesOldValues(DataClient client) {
    final mode =
        widget.mode ??
        widget.query.policy?.mode ??
        client.config.defaultPolicy.mode;
    return mode == ReadMode.networkFirst || mode == ReadMode.networkOnly;
  }

  void _onEnded() {
    // The stream ends when the scope changes. Anything else would only fail
    // again.
    if (_snapshot.failure is ScopeChangedFailure && !_client!.isClosed) {
      _listen();
      _show(_snapshot);
    }
  }

  void _show(DataSnapshot<T> snapshot) {
    if (!mounted) return;
    _snapshot = snapshot;
    if (widget.select(snapshot) != _selected) setState(() {});
  }

  /// Called when the app is hidden or returns, outside of any build.
  void _onVisibility() {
    _updatePaused();
    if (!_paused) setState(() {});
  }

  void _updatePaused() {
    final paused = !_onScreen || !(_visible?.value ?? true);
    if (paused == _paused) return;
    _paused = paused;
    if (paused) {
      _subscription?.pause();
      return;
    }
    final client = _client!;
    if (client.isClosed) return;
    if (client.scope != _scope) {
      // Do not show another user's data, not even for a frame.
      _listen();
    } else {
      // The stream knows better than memory what this widget may show.
      if (!_hidesOldValues(client)) _snapshot = _current(client);
      _subscription?.resume();
    }
  }

  @override
  Widget build(BuildContext context) {
    _selected = widget.select(_snapshot);
    return widget.builder(context, _selected);
  }
}
