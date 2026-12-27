import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:headwater/headwater.dart';

import 'client_scope.dart';

/// Opens a paged list and builds from what is loaded.
///
/// ```dart
/// PagedBuilder(
///   query: articles,
///   builder: (context, snapshot, pager) {
///     if (snapshot.isLoading) return const LoadingView();
///     if (!snapshot.hasValue) return RetryView(onRetry: pager.loadNext);
///     return PagedListView(
///       pager: pager,
///       snapshot: snapshot,
///       itemBuilder: (context, article) => ArticleTile(article),
///     );
///   },
/// );
/// ```
///
/// You can create the query in `build`. The list starts again only when its key
/// changes, so put every filter in the key. While it is off screen or the app
/// is hidden, it pauses.
class PagedBuilder<T, C extends Object> extends StatefulWidget {
  /// Creates a widget that shows [query].
  const PagedBuilder({
    required this.query,
    required this.builder,
    this.from,
    this.client,
    super.key,
  });

  /// The list to show.
  final InfiniteDataQuery<T, C> query;

  /// Builds from what is loaded. Use the pager to load more.
  final Widget Function(
    BuildContext context,
    PagedSnapshot<T> snapshot,
    Pager<T, C> pager,
  )
  builder;

  /// Where to start instead of at the first page. Read once for each key.
  final C? from;

  /// The client to use instead of the one from [DataClientScope].
  final DataClient? client;

  @override
  State<PagedBuilder<T, C>> createState() => _PagedBuilderState<T, C>();
}

class _PagedBuilderState<T, C extends Object>
    extends State<PagedBuilder<T, C>> {
  DataClient? _client;
  DataScope? _scope;
  Pager<T, C>? _pager;
  StreamSubscription<PagedSnapshot<T>>? _subscription;
  ValueListenable<bool>? _visible;
  bool _onScreen = true;
  bool _isPaused = false;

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
      _open();
    }
    _updatePaused();
  }

  @override
  void didUpdateWidget(PagedBuilder<T, C> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final client = widget.client ?? DataClientScope.of(context);
    if (!identical(client, _client) ||
        widget.query.key != oldWidget.query.key) {
      _client = client;
      _open();
    }
  }

  @override
  void dispose() {
    _visible?.removeListener(_onVisibility);
    unawaited(_subscription?.cancel());
    _pager?.close();
    super.dispose();
  }

  void _open() {
    unawaited(_subscription?.cancel());
    _subscription = null;
    final old = _pager;
    final client = _client!;
    _scope = client.scope;
    if (!client.isClosed) {
      final pager = _pager = client.openPages(widget.query, from: widget.from);
      if (_isPaused) pager.pause();
      _subscription = pager.stream.listen((_) {
        if (!mounted || !identical(pager, _pager)) return;
        // It ends when the scope changes. Start again for the new one.
        if (pager.isClosed && !client.isClosed && !_isPaused) _open();
        setState(() {});
      });
    }
    // Only now, so that pages both lists need stay loaded.
    old?.close();
  }

  /// Called when the app is hidden or returns, outside of any build.
  void _onVisibility() {
    _updatePaused();
    if (!_isPaused) setState(() {});
  }

  void _updatePaused() {
    final isPaused = !_onScreen || !(_visible?.value ?? true);
    if (isPaused == _isPaused) return;
    _isPaused = isPaused;
    if (isPaused) {
      _pager?.pause();
    } else if (_client!.scope != _scope && !_client!.isClosed) {
      // Do not show another user's data, not even for a frame.
      _open();
    } else {
      _pager?.resume();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pager = _pager;
    if (pager == null) throw const ClosedFailure();
    return widget.builder(context, pager.snapshot, pager);
  }
}
