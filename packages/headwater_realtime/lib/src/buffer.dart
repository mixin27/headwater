part of 'hub.dart';

/// Counts what is waiting, for one topic or for all of them.
final class _Load {
  _Load([this.parent]);

  final _Load? parent;
  int events = 0;
  int bytes = 0;
  int maxEvents = 0;
  int maxBytes = 0;

  void add(int events, int bytes) {
    this.events += events;
    this.bytes += bytes;
    if (this.events > maxEvents) maxEvents = this.events;
    if (this.bytes > maxBytes) maxBytes = this.bytes;
    parent?.add(events, bytes);
  }
}

/// Events that will be applied next, in order.
final class _Pending<E> {
  _Pending(this.load, {required this.coalesces});

  final _Load load;

  /// Whether a newer event replaces an older one with the same ID.
  final bool coalesces;

  final Map<Object, LiveEvent<E>> _events = {};
  int _bytes = 0;
  int _count = 0;

  int get length => _events.length;
  int get bytes => _bytes;
  bool get isEmpty => _events.isEmpty;

  /// Returns whether an older event was replaced.
  bool add(LiveEvent<E> event) {
    final Object key = coalesces ? event.id! : _count++;
    // Removed first, so the order stays the order of arrival.
    final replaced = _events.remove(key);
    _events[key] = event;
    final bytes = event.size - (replaced?.size ?? 0);
    _bytes += bytes;
    load.add(replaced == null ? 1 : 0, bytes);
    return replaced != null;
  }

  List<LiveEvent<E>> take() {
    final events = _events.values.toList();
    clear();
    return events;
  }

  void clear() {
    load.add(-_events.length, -_bytes);
    _events.clear();
    _bytes = 0;
  }
}

/// Events that arrived too early, because earlier ones are missing or data is
/// still loading.
final class _Held<E> {
  _Held(this.load, {required this.coalesces});

  final _Load load;
  final bool coalesces;

  /// By position, or by order of arrival if there are no positions.
  final SplayTreeMap<int, LiveEvent<E>> _events = SplayTreeMap();

  /// Which event is the newest for each ID, if older ones are not kept.
  final Map<Object, int> _newest = {};

  /// Which positions were received, without overlaps, by their start. Needed
  /// because replaced events are gone.
  final SplayTreeMap<int, int> _ranges = SplayTreeMap();
  int _arrivals = 0;
  int _bytes = 0;

  int get length => _events.length;
  int get bytes => _bytes;
  bool get isEmpty => _events.isEmpty;

  /// The newest position, or `null` if there is none.
  int? get last => _ranges.isEmpty ? null : _ranges[_ranges.lastKey()!];

  /// Returns whether it was new, and whether another event was replaced.
  (bool, bool) add(LiveEvent<E> event) {
    final position = event.position;
    final key = position ?? _arrivals++;
    if (position != null) {
      if (!coalesces && _events.containsKey(key)) return (false, false);
      if (!_cover(event.first!, position)) return (false, false);
    }
    var replaced = false;
    if (coalesces) {
      final newest = _newest[event.id!];
      if (newest != null) {
        if (newest > key) return (true, true);
        replaced = true;
        _remove(newest);
      }
      _newest[event.id!] = key;
    }
    _events[key] = event;
    _bytes += event.size;
    load.add(1, event.size);
    return (true, replaced);
  }

  /// Notes that `first` to `last` arrived. Returns `false` if all of it had.
  bool _cover(int first, int last) {
    var start = first;
    var end = last;
    final before = _ranges.lastKeyBefore(first + 1);
    if (before != null && _ranges[before]! >= first - 1) {
      if (_ranges[before]! >= last) return false;
      start = before;
    }
    for (
      var next = _ranges.firstKeyAfter(start);
      next != null && next <= end + 1;
      next = _ranges.firstKeyAfter(start)
    ) {
      final reach = _ranges.remove(next)!;
      if (reach > end) end = reach;
    }
    _ranges[start] = end;
    return true;
  }

  /// Takes the events that follow [position] without a gap, and forgets those
  /// up to it. Returns them and the position they reach.
  ///
  /// Without a [position] everything up to the first gap is taken.
  (List<LiveEvent<E>>, int?) takeAfter(int? position) {
    if (_events.isEmpty) return (const [], position);
    final start = _ranges.firstKey()!;
    // Asked for every event that arrives while one is missing.
    if (position != null && start > position + 1) return (const [], position);
    var reached = position ?? start - 1;
    final taken = <LiveEvent<E>>[];
    if (coalesces) {
      final before = _ranges.lastKeyBefore(reached + 2);
      if (before != null && _ranges[before]! > reached) {
        reached = _ranges[before]!;
      }
      for (final MapEntry(:key, :value) in _events.entries) {
        if (key > reached) break;
        if (position == null || key > position) taken.add(value);
      }
    } else {
      final before = _ranges.lastKeyBefore(reached + 2);
      final end = before == null ? reached : _ranges[before]!;
      for (final MapEntry(:key, :value) in _events.entries) {
        if (key > end) break;
        if (value.first! == reached + 1) {
          taken.add(value);
          reached = key;
        }
      }
    }
    _dropThrough(reached);
    return (taken, reached);
  }

  /// Takes everything up to [position], whether something is missing or not.
  List<LiveEvent<E>> takeThrough(int position) {
    final taken = [
      for (final MapEntry(:key, :value) in _events.entries)
        if (key <= position) value,
    ];
    _dropThrough(position);
    return taken;
  }

  /// Everything, without removing it.
  List<LiveEvent<E>> get all => _events.values.toList();

  void _dropThrough(int position) {
    while (_events.isNotEmpty && _events.firstKey()! <= position) {
      final key = _events.firstKey()!;
      final id = _events[key]!.id;
      if (coalesces && _newest[id] == key) _newest.remove(id);
      _remove(key);
    }
    while (_ranges.isNotEmpty && _ranges.firstKey()! <= position) {
      final end = _ranges.remove(_ranges.firstKey())!;
      if (end > position) _ranges[position + 1] = end;
    }
  }

  void _remove(int key) {
    final event = _events.remove(key)!;
    _bytes -= event.size;
    load.add(-1, -event.size);
  }

  void clear() {
    load.add(-_events.length, -_bytes);
    _events.clear();
    _newest.clear();
    _ranges.clear();
    _bytes = 0;
  }
}
