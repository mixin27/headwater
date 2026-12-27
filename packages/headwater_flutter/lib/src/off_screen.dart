import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'client_scope.dart';

/// Tells a widget to pause while it is off screen or the app is hidden.
mixin PausesOffScreen<W extends StatefulWidget> on State<W> {
  ValueListenable<bool>? _visible;
  bool _onScreen = true;

  /// Whether the widget is paused now.
  bool isPaused = false;

  /// Called after [isPaused] changed.
  void onPausedChanged();

  /// Follows what is above the widget. Call it at the end of
  /// [didChangeDependencies].
  void followVisibility() {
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
    _update();
  }

  /// Called when the app is hidden or returns, outside of any build.
  void _onVisibility() {
    _update();
    if (!isPaused) setState(() {});
  }

  void _update() {
    final isPaused = !_onScreen || !(_visible?.value ?? true);
    if (isPaused == this.isPaused) return;
    this.isPaused = isPaused;
    onPausedChanged();
  }

  @override
  void dispose() {
    _visible?.removeListener(_onVisibility);
    super.dispose();
  }
}
