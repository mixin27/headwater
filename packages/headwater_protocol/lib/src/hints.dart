import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_realtime/headwater_realtime.dart';
import 'package:headwater_sync/headwater_sync.dart';

import 'requests.dart';
import 'server.dart';

const _isWeb = bool.fromEnvironment('dart.library.js_interop');

/// Reads changes when the server says that there are some. Get one from
/// [HeadwaterServer.follow].
///
/// A lost connection is opened again after a random and growing time. Without
/// one, the engine still reads at the times in its [SyncPolicy].
final class ServerHints implements ClientExtension {
  /// Starts to follow the feeds of [sync].
  ServerHints(this._server, this._sync) {
    _link = _sync.client.attach(this);
    if (!_isWeb && _sync.feeds.isNotEmpty) _connectAfter(Duration.zero);
  }

  /// Without a sign of life for this long, a connection counts as lost.
  static const _silence = Duration(seconds: 75);

  /// A connection that lasts this long was not a failure.
  static const _steady = Duration(minutes: 1);

  static const _firstWait = Duration(seconds: 5);
  static const _longestWait = Duration(minutes: 2);

  final HeadwaterServer _server;
  final SyncEngine _sync;
  late final ClientLink _link;
  CancelController? _connection;
  Timer? _timer;
  int _failures = 0;
  bool _isConnected = false;
  bool _isClosed = false;

  /// Whether the server would say now if something changed.
  bool get isConnected => _isConnected;

  /// Ends the connection.
  void close() {
    if (_isClosed) return;
    _isClosed = true;
    _link.detach();
    _disconnect();
  }

  void _disconnect() {
    _timer?.cancel();
    _timer = null;
    _connection?.cancel();
    _connection = null;
    _isConnected = false;
  }

  void _connectAfter(Duration wait) {
    _disconnect();
    if (_isClosed) return;
    _timer = _link.clock.schedule(wait, () => unawaited(_connect()));
  }

  Future<void> _connect() async {
    final connection = _connection = CancelController();
    bool isCurrent() => identical(_connection, connection);
    void listenForSilence() {
      _timer?.cancel();
      _timer = _link.clock.schedule(_silence, () => _retry(null));
    }

    final start = _link.clock.elapsed();
    DataFailure? failure;
    try {
      listenForSilence();
      final response = await requestFrom<ResponseBody>(
        _server,
        _sync.client.scope,
        connection.signal,
        'GET',
        'subscribe',
        ResponseType.stream,
        query: {
          'feed': [for (final feed in _sync.feeds) feed.name],
        },
      );
      final body = response.data!;
      if (response.statusCode != 200) {
        final text = await utf8.decodeStream(body.stream);
        failure = switch (refusalOf(response, text)) {
          final DataFailure failure => failure,
          _ when response.statusCode == 403 => const AccessFailure(
            AccessProblem.forbidden,
          ),
          _ => null,
        };
      } else {
        await for (final event in readServerSentEvents(body.stream)) {
          if (!isCurrent()) return;
          listenForSilence();
          if (event.event != 'ready' && event.event != 'changed') continue;
          _isConnected = true;
          _sync.syncNow().ignore();
        }
      }
    } on ClosedFailure {
      return close();
    } on DataFailure catch (problem) {
      failure = problem;
    } on Object {
      // The connection broke, or the answer is not a stream of events.
    }
    if (!isCurrent()) return;
    if (_link.clock.elapsed() - start >= _steady) _failures = 0;
    _retry(failure);
  }

  void _retry(DataFailure? failure) {
    _disconnect();
    // Trying again changes nothing until someone signs in.
    if (failure is AccessFailure) return;
    var longest = _firstWait * (1 << _failures.clamp(0, 6));
    if (longest > _longestWait) longest = _longestWait;
    _failures++;
    // Not all at the same time when a server starts again.
    _connectAfter(longest * _link.random.nextDouble());
  }

  @override
  void scopeChanged() {
    if (_isWeb || _sync.feeds.isEmpty) return;
    _failures = 0;
    _connectAfter(Duration.zero);
  }

  @override
  void revalidate(Duration delay) {
    if (_isWeb || _sync.feeds.isEmpty || _isConnected) return;
    _failures = 0;
    _connectAfter(delay);
  }

  @override
  void clientClosed() {
    _isClosed = true;
    _disconnect();
  }
}
