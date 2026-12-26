import 'dart:async';

import 'failure.dart';

/// Tells a fetcher that nobody needs its result anymore.
///
/// Connect it to your HTTP client to stop the transfer. Ignoring it is safe:
/// a late result is discarded.
abstract interface class CancelSignal {
  /// Whether cancellation was requested.
  bool get isCancelled;

  /// Completes when cancellation is requested. Otherwise it never completes.
  Future<void> get whenCancelled;

  /// Throws a [CancelledFailure] if cancellation was requested.
  void throwIfCancelled();
}

/// Creates a [CancelSignal] and triggers it.
final class CancelController {
  final _Signal _signal = _Signal();

  /// The signal to hand to the work.
  CancelSignal get signal => _signal;

  /// Requests cancellation. Repeated calls do nothing.
  void cancel() {
    if (!_signal._completer.isCompleted) _signal._completer.complete();
  }
}

final class _Signal implements CancelSignal {
  final Completer<void> _completer = Completer<void>();

  @override
  bool get isCancelled => _completer.isCompleted;

  @override
  Future<void> get whenCancelled => _completer.future;

  @override
  void throwIfCancelled() {
    if (isCancelled) throw const CancelledFailure();
  }
}
