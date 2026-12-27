import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_realtime/headwater_realtime.dart';

/// Provides a [DataClient] to the widgets below it.
///
/// Put one above your app's navigator. It also follows the app's lifecycle:
/// widgets stop polling while the app is hidden, and data that is out of date
/// reloads when the app returns. If the system runs low on memory, values that
/// no widget uses are removed from memory.
class DataClientScope extends StatefulWidget {
  /// Creates a client once and closes it when this widget is removed.
  const DataClientScope({
    required DataClient Function() this.create,
    required this.child,
    this.revalidateOnResume = true,
    super.key,
  }) : client = null,
       live = null;

  /// Provides an existing client. You close it yourself.
  ///
  /// Use this if the client has a store, so you can close the store after it.
  const DataClientScope.value({
    required DataClient this.client,
    required this.child,
    this.live,
    this.revalidateOnResume = true,
    super.key,
  }) : create = null;

  /// Creates the client that this widget owns.
  final DataClient Function()? create;

  /// The client that someone else owns.
  final DataClient? client;

  /// The hub for live topics, if you created one for [client] yourself.
  final LiveHub? live;

  /// Whether to call [DataClient.revalidate] when the app returns.
  final bool revalidateOnResume;

  /// The widgets that can use the client.
  final Widget child;

  /// Returns the nearest client and rebuilds [context] if it is replaced.
  static DataClient of(BuildContext context) {
    final client = maybeOf(context);
    if (client != null) return client;
    throw FlutterError.fromParts([
      ErrorSummary('There is no DataClientScope above this widget.'),
      ErrorHint('Put a DataClientScope above your app.'),
      context.describeElement('The widget that needs it'),
    ]);
  }

  /// Like [of], but returns `null` if there is no client.
  static DataClient? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<InheritedDataClient>()?.client;

  /// Returns the hub for live topics of the nearest client. It is created when
  /// something needs it, and it closes with the client.
  static LiveHub liveOf(BuildContext context) {
    of(context);
    return context
        .dependOnInheritedWidgetOfExactType<InheritedDataClient>()!
        .live();
  }

  @override
  State<DataClientScope> createState() => _DataClientScopeState();
}

class _DataClientScopeState extends State<DataClientScope>
    with WidgetsBindingObserver {
  DataClient? _owned;
  late final AppLifecycleListener _lifecycle;
  final ValueNotifier<bool> _visible = ValueNotifier(true);

  LiveHub? _live;

  LiveHub _liveHub() {
    final given = widget.live;
    if (given != null) return given;
    final live = _live;
    if (live != null && identical(live.client, _client)) return live;
    live?.close();
    return _live = LiveHub(_client);
  }

  DataClient get _client => widget.client ?? (_owned ??= widget.create!());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lifecycle = AppLifecycleListener(
      onHide: () => _visible.value = false,
      onShow: () {
        _visible.value = true;
        final client = _client;
        if (widget.revalidateOnResume && !client.isClosed) client.revalidate();
      },
    );
    final state = WidgetsBinding.instance.lifecycleState;
    _visible.value =
        state != AppLifecycleState.hidden && state != AppLifecycleState.paused;
  }

  @override
  void didHaveMemoryPressure() {
    final client = _client;
    if (!client.isClosed) client.releaseMemory();
  }

  @override
  void didUpdateWidget(DataClientScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.client != null) _closeOwned();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lifecycle.dispose();
    _visible.dispose();
    _live?.close();
    _closeOwned();
    super.dispose();
  }

  void _closeOwned() {
    final owned = _owned;
    _owned = null;
    if (owned != null) unawaited(owned.close());
  }

  @override
  Widget build(BuildContext context) => InheritedDataClient(
    client: _client,
    live: _liveHub,
    visible: _visible,
    child: widget.child,
  );
}

/// Passes the client and the app's visibility down the tree.
class InheritedDataClient extends InheritedWidget {
  /// Creates the widget.
  const InheritedDataClient({
    required this.client,
    required this.live,
    required this.visible,
    required super.child,
    super.key,
  });

  /// The client.
  final DataClient client;

  /// Returns the hub for live topics.
  final LiveHub Function() live;

  /// Whether the app is visible. Frames stop while it is hidden, so widgets
  /// listen to this instead of waiting for a rebuild.
  final ValueListenable<bool> visible;

  @override
  bool updateShouldNotify(InheritedDataClient oldWidget) =>
      !identical(client, oldWidget.client);
}
