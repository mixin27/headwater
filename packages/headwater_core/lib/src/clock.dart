import 'dart:async';

/// The source of time for a client. Replace it in tests.
abstract interface class Clock {
  /// The current wall-clock time in UTC. It can jump when a device's clock is
  /// corrected.
  DateTime nowUtc();

  /// Time since an arbitrary start. It never goes backwards, but on some
  /// devices it stops while the device sleeps.
  Duration elapsed();

  /// Runs [callback] once after [delay], unless the timer is cancelled first.
  Timer schedule(Duration delay, void Function() callback);
}

/// The real clock.
final class SystemClock implements Clock {
  /// Creates a clock whose [elapsed] starts at zero.
  SystemClock();

  final Stopwatch _stopwatch = Stopwatch()..start();

  @override
  DateTime nowUtc() => DateTime.now().toUtc();

  @override
  Duration elapsed() => _stopwatch.elapsed;

  @override
  Timer schedule(Duration delay, void Function() callback) =>
      Timer(delay, callback);
}
