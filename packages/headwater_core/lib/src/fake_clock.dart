import 'dart:async';

import 'clock.dart';

/// A [Clock] that moves only when told to.
final class FakeClock implements Clock {
  /// Creates a clock that reads [start], or 2026-01-01 UTC by default.
  FakeClock({DateTime? start}) : _wall = (start ?? DateTime.utc(2026)).toUtc();

  DateTime _wall;
  Duration _elapsed = Duration.zero;
  final List<_FakeTimer> _timers = [];

  /// How many timers are waiting to run.
  int get activeTimers => _timers.length;

  @override
  DateTime nowUtc() => _wall;

  @override
  Duration elapsed() => _elapsed;

  @override
  Timer schedule(Duration delay, void Function() callback) {
    final wait = delay.isNegative ? Duration.zero : delay;
    // Real timers run in the zone that created them.
    final timer = _FakeTimer(
      this,
      _elapsed + wait,
      Zone.current.bindCallback(callback),
    );
    _timers.add(timer);
    return timer;
  }

  static const int _maxTimersPerInstant = 10000;

  /// Moves both clocks forward and runs the timers that come due, in order.
  ///
  /// Throws a [StateError] if timers keep scheduling each other without any
  /// time passing.
  void advance(Duration duration) {
    if (duration.isNegative) {
      throw ArgumentError.value(duration, 'duration', 'must not be negative');
    }
    final target = _elapsed + duration;
    var ranNow = 0;
    while (true) {
      _FakeTimer? next;
      for (final timer in _timers) {
        if (timer._due <= target && (next == null || timer._due < next._due)) {
          next = timer;
        }
      }
      if (next == null) break;
      ranNow = next._due > _elapsed ? 0 : ranNow + 1;
      if (ranNow > _maxTimersPerInstant) {
        throw StateError('Timers keep rescheduling without time passing.');
      }
      _moveTo(next._due);
      _timers.remove(next);
      next._callback();
    }
    _moveTo(target);
  }

  /// Moves only the wall clock, like a clock correction or a device that
  /// slept. [offset] can be negative. No timers run.
  void shiftWallClock(Duration offset) => _wall = _wall.add(offset);

  void _moveTo(Duration elapsed) {
    if (elapsed <= _elapsed) return;
    _wall = _wall.add(elapsed - _elapsed);
    _elapsed = elapsed;
  }
}

final class _FakeTimer implements Timer {
  _FakeTimer(this._clock, this._due, this._callback);

  final FakeClock _clock;
  final Duration _due;
  final void Function() _callback;

  @override
  bool get isActive => _clock._timers.contains(this);

  @override
  int get tick => isActive ? 0 : 1;

  @override
  void cancel() => _clock._timers.remove(this);
}
