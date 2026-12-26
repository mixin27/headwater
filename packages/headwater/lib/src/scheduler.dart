part of 'client.dart';

/// A request's place in a [_Pool].
final class _Ticket {
  _Ticket({
    required this.priority,
    required this.since,
    required this.onStart,
    required this.onRejected,
    required this.isBlocked,
    this.group,
  });

  RequestPriority priority;
  final Duration since;
  final String? group;
  void Function() onStart;
  final void Function() onRejected;

  /// Whether the scope is waiting for the user to be signed in again.
  final bool Function() isBlocked;

  late final int order;
  Timer? grace;

  /// Whether it already ran, and waits to continue.
  bool resuming = false;
}

/// Limits how many requests run at once, and picks which goes next.
final class _Pool {
  _Pool(
    this.clock, {
    required this.total,
    required this.perGroup,
    required this.background,
    required this.maxWaiting,
  });

  /// Waiting this long raises a request by one priority level.
  static const Duration _agingStep = Duration(seconds: 5);

  final Clock clock;
  final int total;
  final int perGroup;
  final int background;
  final int maxWaiting;

  final List<_Ticket> waiting = [];
  final Set<_Ticket> running = {};
  int _order = 0;

  void submit(_Ticket ticket) {
    ticket.order = _order++;
    waiting.add(ticket);
    pump();
    if (waiting.length <= maxWaiting || !waiting.contains(ticket)) return;
    // Give up speculative work before work somebody asked for.
    final rejected = waiting.lastWhere(
      (t) => t.priority == RequestPriority.prefetch && !t.resuming,
      orElse: () => ticket,
    );
    waiting.remove(rejected);
    scheduleMicrotask(rejected.onRejected);
  }

  /// Starts everything that is allowed to run.
  void pump() {
    while (running.length < total) {
      _Ticket? next;
      for (final ticket in waiting) {
        if (_mayStart(ticket) && (next == null || _before(ticket, next))) {
          next = ticket;
        }
      }
      if (next == null) return;
      waiting.remove(next);
      running.add(next);
      next.onStart();
    }
  }

  bool _mayStart(_Ticket ticket) {
    if (ticket.isBlocked()) return false;
    if (ticket.priority._isBackground &&
        running.where((t) => t.priority._isBackground).length >= background) {
      return false;
    }
    final group = ticket.group;
    return group == null ||
        running.where((t) => t.group == group).length < perGroup;
  }

  bool _before(_Ticket a, _Ticket b) {
    final byRank = _rank(a).compareTo(_rank(b));
    return byRank == 0 ? a.order < b.order : byRank < 0;
  }

  int _rank(_Ticket ticket) {
    final waited = clock.elapsed() - ticket.since;
    final raised =
        ticket.priority.index -
        waited.inMicroseconds ~/ _agingStep.inMicroseconds;
    return raised < 0 ? 0 : raised;
  }

  /// Frees the ticket's place, whether it was running or waiting.
  void release(_Ticket ticket) {
    ticket.grace?.cancel();
    ticket.grace = null;
    if (waiting.remove(ticket) && ticket.resuming) ticket.onStart();
    if (running.remove(ticket)) pump();
  }

  /// Frees the place of cancelled work once it stops, or after [delay] if it
  /// ignores cancellation.
  void releaseAfter(_Ticket ticket, Duration delay) {
    if (!running.contains(ticket)) return release(ticket);
    ticket.grace ??= clock.schedule(delay, () => release(ticket));
  }

  /// Lets others run while [ticket]'s work waits for another request.
  void suspend(_Ticket ticket) {
    if (running.remove(ticket)) pump();
  }

  /// Completes once suspended work may continue, or no longer needs a place.
  Future<void> resume(_Ticket ticket) {
    final ready = Completer<void>();
    ticket
      ..resuming = true
      ..onStart = () {
        ticket.resuming = false;
        ready.complete();
      };
    waiting.add(ticket);
    pump();
    return ready.future;
  }

  void clear() {
    for (final ticket in running) {
      ticket.grace?.cancel();
    }
    waiting.clear();
    running.clear();
  }
}
