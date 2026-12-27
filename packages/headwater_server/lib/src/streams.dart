import 'dart:async';
import 'dart:convert';

import 'package:shelf/shelf.dart';

import 'store.dart';

/// How often a stream shows that it is alive, and access is checked again.
const heartbeat = Duration(seconds: 25);

/// Tells devices that something changed.
final class ChangeStreams {
  /// Creates it without streams.
  ChangeStreams({
    required this.store,
    required this.interval,
    required this.collectionsOf,
  });

  /// Says what changed.
  final SyncStore<Object?> store;

  /// The shortest time between two hints on one stream.
  final Duration interval;

  /// What a feed contains.
  final Set<String> Function(String feed) collectionsOf;

  final Set<_ChangeStream> _streams = {};
  Future<Future<void> Function()>? _listening;
  bool _isClosed = false;

  /// Opens a stream. [isCurrent] says from time to time whether the user still
  /// has the same access.
  Future<Response> open(
    String partition,
    Set<String> feeds,
    Future<bool> Function() isCurrent,
  ) async {
    // Before the device hears that it is ready, so that no change is missed.
    await _listen();
    if (_isClosed) throw StateError('The server is closed.');
    final stream = _ChangeStream(this, partition, feeds, isCurrent);
    _streams.add(stream);
    return Response.ok(
      stream.body,
      headers: const {
        'content-type': 'text/event-stream',
        'cache-control': 'no-store, no-transform',
        'x-accel-buffering': 'no',
      },
      // A stream has to show at once that it is open.
      context: const {'shelf.io.buffer_output': false},
    );
  }

  Future<void> _listen() async {
    if (_isClosed) throw StateError('The server is closed.');
    final listening = _listening ??= store.listen(_changed);
    try {
      await listening;
    } on Object {
      if (identical(_listening, listening)) _listening = null;
      rethrow;
    }
  }

  void _changed(String? partition, Set<String>? collections) {
    for (final stream in _streams.toList()) {
      if (partition != null && partition != stream.partition) continue;
      final feeds = [
        for (final feed in stream.feeds)
          if (collections == null ||
              collectionsOf(feed).any(collections.contains))
            feed,
      ];
      if (feeds.isNotEmpty) stream.changed(feeds);
    }
  }

  /// Ends all streams.
  Future<void> close() async {
    _isClosed = true;
    for (final stream in _streams.toList()) {
      stream.end();
    }
    final listening = _listening;
    _listening = null;
    if (listening == null) return;
    final Future<void> Function() stop;
    try {
      stop = await listening;
    } on Object {
      return;
    }
    await stop();
  }
}

final class _ChangeStream {
  _ChangeStream(this._all, this.partition, this.feeds, this._isCurrent) {
    _body.add(utf8.encode('event: ready\ndata: {}\n\n'));
  }

  final ChangeStreams _all;
  final String partition;
  final Set<String> feeds;
  final Future<bool> Function() _isCurrent;

  final Set<String> _waiting = {};
  Timer? _pause;
  late final Timer _beat = Timer.periodic(heartbeat, (_) => _onBeat());
  late final StreamController<List<int>> _body = StreamController(
    onListen: () {
      _beat;
      _flush();
    },
    onResume: _flush,
    onCancel: _release,
  );

  Stream<List<int>> get body => _body.stream;

  void changed(Iterable<String> feeds) {
    _waiting.addAll(feeds);
    if (_pause == null) _flush();
  }

  void _flush() {
    // A device that does not read gets one hint later instead of many.
    if (_pause != null ||
        _waiting.isEmpty ||
        _body.isClosed ||
        _body.isPaused) {
      return;
    }
    final data = jsonEncode({'feeds': _waiting.toList()});
    _body.add(utf8.encode('event: changed\ndata: $data\n\n'));
    _waiting.clear();
    _pause = Timer(_all.interval, () {
      _pause = null;
      _flush();
    });
  }

  Future<void> _onBeat() async {
    if (_body.isPaused) return end();
    _body.add(utf8.encode(':\n\n'));
    bool isStill;
    try {
      isStill = await _isCurrent();
    } on Object {
      // Nobody is signed in, or it cannot be checked.
      isStill = false;
    }
    if (!isStill) end();
  }

  void _release() {
    _pause?.cancel();
    _beat.cancel();
    _all._streams.remove(this);
  }

  void end() {
    _release();
    _body.close().ignore();
  }
}
