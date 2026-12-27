import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'runner.dart';

/// A JSON object.
typedef Json = Map<String, Object?>;

/// How long the server may take for an answer or an event.
const patience = Duration(seconds: 10);

/// The answer to a request.
typedef Answer = ({int status, Object? body, HttpHeaders headers});

/// The server that is tested. It has to be the shop that the protocol describes.
final class TestServer {
  /// Creates a server at [url], such as `http://localhost:8080/sync`.
  ///
  /// [control] is where it takes actions such as `reset`. With a [command], it is
  /// started here, and can be killed. Without one, it has to run already.
  TestServer({required this.url, required this.control, this.command});

  /// The address in front of `/v1`.
  final Uri url;

  /// Where the server takes actions.
  final Uri control;

  /// Starts the server. The process must be the server itself, because it is
  /// killed.
  final List<String>? command;

  /// What the process printed last, to explain why it does not start.
  final List<String> output = [];

  Process? _process;
  HttpClient _http = _newClient();

  static HttpClient _newClient() =>
      HttpClient()..connectionTimeout = const Duration(seconds: 5);

  /// Whether the process of the server can be killed.
  bool get canCrash => command != null;

  /// Starts the server, if there is a [command], and waits until it answers.
  Future<void> start() async {
    if (command case [final program, ...final arguments]) {
      if (await _isOpen()) {
        throw CheckFailed(
          'Something else uses port ${url.port} already. If it is the server, '
          'the command starts it through another process, such as npm. Use a '
          'command that is the server itself.',
        );
      }
      final process = _process = await Process.start(program, arguments);
      for (final stream in [process.stdout, process.stderr]) {
        stream.transform(utf8.decoder).transform(const LineSplitter()).listen((
          line,
        ) {
          output.add(line);
          if (output.length > 20) output.removeAt(0);
        }, onError: (_) {});
      }
    }
    var isOver = false;
    unawaited(_process?.exitCode.then((_) => isOver = true));
    final watch = Stopwatch()..start();
    while (true) {
      try {
        await request('GET', '/v1/capabilities', as: 'anna');
        return;
      } on Object catch (error) {
        if (!isOver && watch.elapsed < const Duration(seconds: 30)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          continue;
        }
        throw CheckFailed(
          'The server does not answer at $url: $error\n${output.join('\n')}',
        );
      }
    }
  }

  Future<bool> _isOpen() async {
    try {
      (await Socket.connect(url.host, url.port)).destroy();
      return true;
    } on SocketException {
      return false;
    }
  }

  /// Ends the server without a warning, if it was started here.
  Future<void> kill() async {
    final process = _process;
    _process = null;
    if (process == null) return;
    process.kill(ProcessSignal.sigkill);
    await process.exitCode;
    // Its connections are gone.
    _http.close(force: true);
    _http = _newClient();
  }

  /// Ends the server and starts it again.
  Future<void> restart() async {
    if (!canCrash) return perform({'do': 'restart'});
    await kill();
    await start();
  }

  /// Ends the server and all connections.
  Future<void> close() async {
    await kill();
    _http.close(force: true);
  }

  /// Makes the server do something by itself.
  Future<void> perform(Json action) async {
    final request = await _http.postUrl(control).timeout(patience);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(action));
    final response = await request.close().timeout(patience);
    final text = await utf8.decodeStream(response).timeout(patience);
    if (response.statusCode ~/ 100 != 2) {
      throw CheckFailed(
        'The server cannot do $action: ${response.statusCode} $text',
      );
    }
  }

  /// Sends a request and reads the answer, which must be JSON.
  Future<Answer> request(
    String method,
    String path, {
    String? as,
    Map<String, String>? query,
    Map<String, String>? headers,
    String? text,
  }) async {
    final request = await _open(method, path, as, query, headers, text);
    final response = await request.close().timeout(patience);
    final content = await utf8.decodeStream(response).timeout(patience);
    Object? body;
    try {
      body = jsonDecode(content);
    } on FormatException {
      throw CheckFailed(
        '$method $path: status ${response.statusCode} without JSON: '
        '${content.length > 200 ? content.substring(0, 200) : content}',
      );
    }
    return (status: response.statusCode, body: body, headers: response.headers);
  }

  Future<HttpClientRequest> _open(
    String method,
    String path,
    String? as,
    Map<String, String>? query,
    Map<String, String>? headers,
    String? text,
  ) async {
    final base = Uri.parse('$url$path');
    final request = await _http
        .openUrl(
          method,
          query == null || query.isEmpty
              ? base
              : base.replace(queryParameters: query),
        )
        .timeout(patience);
    if (as != null) request.headers.set('authorization', 'Bearer $as');
    if (text != null) request.headers.set('content-type', 'application/json');
    headers?.forEach(request.headers.set);
    if (text != null) {
      final bytes = utf8.encode(text);
      request
        ..contentLength = bytes.length
        ..add(bytes);
    }
    return request;
  }

  /// Opens a stream of hints.
  Future<EventReader> listen(String as, {String feed = 'shop'}) async {
    // Its own connection, so that many can be open.
    final http = _newClient();
    try {
      final request = await http
          .getUrl(Uri.parse('$url/v1/subscribe?feed=$feed'))
          .timeout(patience);
      request.headers.set('authorization', 'Bearer $as');
      final response = await request.close().timeout(patience);
      final type = response.headers.contentType?.mimeType;
      if (response.statusCode != 200 || type != 'text/event-stream') {
        throw CheckFailed(
          'GET /v1/subscribe: status ${response.statusCode}, type $type',
        );
      }
      return EventReader._(http, response);
    } on Object {
      http.close(force: true);
      rethrow;
    }
  }

  /// Sends writes and returns their results.
  Future<List<Json>> push(List<Json> writes, {String as = 'anna'}) async {
    final (:status, :body, headers: _) = await request(
      'POST',
      '/v1/push',
      as: as,
      text: jsonEncode({'writes': writes}),
    );
    if (status != 200) throw CheckFailed('POST /v1/push: $status $body');
    final results = _listIn(body, 'results', 'POST /v1/push');
    if (results.length != writes.length ||
        results.indexed.any((each) => each.$2['id'] != writes[each.$1]['id'])) {
      throw CheckFailed('POST /v1/push: the results do not match: $body');
    }
    return results;
  }

  /// Reads a page. Returns `null` if the cursor is not valid any longer.
  Future<Page?> pull({String? cursor, int? limit, String as = 'anna'}) async {
    final (:status, :body, headers: _) = await request(
      'GET',
      '/v1/pull',
      as: as,
      query: {'feed': 'shop', 'cursor': ?cursor, 'limit': ?limit?.toString()},
    );
    if (status == 410) return null;
    if (status != 200) throw CheckFailed('GET /v1/pull: $status $body');
    final records = _listIn(body, 'records', 'GET /v1/pull');
    if (body case {
      'cursor': final String next,
      'hasMore': final bool hasMore,
    }) {
      if (hasMore && next == cursor) {
        throw CheckFailed('There is more, but the cursor stays the same.');
      }
      return (records: records, cursor: next, hasMore: hasMore);
    }
    throw CheckFailed('GET /v1/pull: a field is missing: $body');
  }

  static List<Json> _listIn(Object? body, String name, String where) {
    if (body is Json) {
      final list = body[name];
      if (list is List<Object?> && list.every((each) => each is Json)) {
        return list.cast();
      }
    }
    throw CheckFailed('$where: "$name" is missing: $body');
  }
}

/// A page of records.
typedef Page = ({List<Json> records, String cursor, bool hasMore});

/// An event of a stream. A comment has the name `:`, the end `end`.
typedef StreamEvent = ({String event, Object? data});

/// Reads the events of a stream one by one.
final class EventReader {
  EventReader._(this._http, HttpClientResponse response) {
    _lines = StreamIterator(
      response.transform(utf8.decoder).transform(const LineSplitter()),
    );
  }

  final HttpClient _http;
  late final StreamIterator<String> _lines;

  /// The next event. Comments are left out unless [withComments] is true.
  Future<StreamEvent> next({
    Duration within = patience,
    bool withComments = false,
  }) => _next(withComments).timeout(
    within,
    onTimeout: () =>
        throw CheckFailed('Nothing came within ${within.inSeconds} seconds.'),
  );

  Future<StreamEvent> _next(bool withComments) async {
    var name = 'message';
    final data = <String>[];
    try {
      while (await _lines.moveNext()) {
        final line = _lines.current;
        if (line.isEmpty) {
          if (data.isEmpty) continue;
          return (event: name, data: jsonDecode(data.join('\n')));
        }
        if (line.startsWith(':')) {
          if (withComments) return (event: ':', data: null);
          continue;
        }
        final colon = line.indexOf(':');
        final field = colon < 0 ? line : line.substring(0, colon);
        var value = colon < 0 ? '' : line.substring(colon + 1);
        if (value.startsWith(' ')) value = value.substring(1);
        if (field == 'event') name = value;
        if (field == 'data') data.add(value);
      }
    } on HttpException {
      // The connection broke, which ends the stream too.
    } on SocketException {
      // The same.
    }
    return (event: 'end', data: null);
  }

  /// Ends the connection.
  void close() {
    _http.close(force: true);
  }
}
