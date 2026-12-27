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

/// How many requests a group may have at once, according to its server.
final class _GroupLimit {
  _GroupLimit(this.id, this.places);

  /// Stands for the group in diagnostics, because its name can be an address.
  final int id;

  /// Grows by one after about as many successes as there are places.
  double places;

  /// Requests sent before this one say nothing new about the server.
  int loweredAt = 0;

  /// Nothing is sent until then.
  Duration pausedUntil = Duration.zero;
  Timer? timer;
}

/// Limits how many requests run at once, and picks which goes next.
final class _Pool {
  _Pool(
    this.clock, {
    required this.total,
    required this.perGroup,
    required this.background,
    required this.maxWaiting,
    this.adapts = false,
    this.onLimit,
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

  /// Whether limits follow what servers say.
  final bool adapts;
  final void Function(int limit)? onLimit;
  final Map<String?, _GroupLimit> _limits = {};
  int _limitIds = 0;

  /// Counts sent requests.
  int sent = 0;

  /// The longest that one answer can stop a group. A server may ask for hours,
  /// but often means only one of its functions.
  static const Duration _longestPause = Duration(seconds: 30);

  int _placesOf(String? group) =>
      _limits[group]?.places.floor() ?? _mostPlaces(group);

  int _mostPlaces(String? group) => group == null ? total : perGroup;

  /// Learns from the end of a request that was the [sentAt]th one.
  void report(String? group, int sentAt, DataFailure? failure) {
    if (!adapts) return;
    final known = _limits[group];
    final isOld = known != null && sentAt < known.loweredAt;
    if (failure case TransportFailure(
      :final problem,
      :final statusCode,
      :final retryAfter,
    ) when problem == TransportProblem.rateLimited || statusCode == 503) {
      final limit =
          known ??
          (_limits[group] = _GroupLimit(
            ++_limitIds,
            _mostPlaces(group).toDouble(),
          ));
      if (retryAfter != null) _pause(limit, retryAfter);
      if (isOld) return;
      limit.loweredAt = sent;
      _setPlaces(limit, limit.places / 2);
    } else if (failure == null && known != null && !isOld) {
      final limit = known;
      _setPlaces(limit, limit.places + 1 / limit.places);
      if (limit.places >= _mostPlaces(group) && limit.timer == null) {
        _limits.remove(group);
      }
    }
  }

  void _setPlaces(_GroupLimit limit, double places) {
    final before = limit.places.floor();
    limit.places = places < 1 ? 1 : places;
    final now = limit.places.floor();
    if (now != before) onLimit?.call(now);
  }

  void _pause(_GroupLimit limit, Duration asked) {
    final until =
        clock.elapsed() + (asked > _longestPause ? _longestPause : asked);
    if (until <= limit.pausedUntil) return;
    limit
      ..pausedUntil = until
      ..timer?.cancel()
      ..timer = clock.schedule(until - clock.elapsed(), () {
        limit.timer = null;
        pump();
      });
  }

  List<Map<String, Object>> describe() => [
    for (final MapEntry(key: group, value: limit) in _limits.entries)
      {
        'group': limit.id,
        'places': limit.places.floor(),
        'most': _mostPlaces(group),
        'pausedMs': limit.timer == null
            ? 0
            : (limit.pausedUntil - clock.elapsed()).inMilliseconds,
      },
  ];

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
    if (_limits[group]?.timer != null) return false;
    final places = _placesOf(group);
    return places >= total ||
        running.where((t) => t.group == group).length < places;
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
    for (final limit in _limits.values) {
      limit.timer?.cancel();
    }
    _limits.clear();
    waiting.clear();
    running.clear();
  }
}
