import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_dio/headwater_dio.dart';
import 'package:headwater_sync/headwater_sync.dart';

import 'hints.dart';
import 'messages.dart';

/// A server that follows the headwater sync protocol.
///
/// ```dart
/// final server = HeadwaterServer(
///   dio,
///   'https://example.com/sync',
///   headers: (scope) async => {
///     'authorization': 'Bearer ${await tokens.of(scope.principal)}',
///   },
/// );
///
/// final sync = SyncEngine(client, backend: server.backend, ...);
/// final hints = server.follow(sync);
/// ```
final class HeadwaterServer {
  /// Creates a connection to the server at [path], which is added to the base
  /// address of [dio] if it has none itself.
  ///
  /// [headers] signs in the user of a scope. Unsent writes belong to the scope
  /// they were made in, so use its credentials and not those of whoever is
  /// signed in now. Leave it out only if an interceptor does this.
  HeadwaterServer(this.dio, String path, {this.headers, this.pageSize})
    : path = path.endsWith('/') ? path.substring(0, path.length - 1) : path;

  /// Makes the requests.
  final Dio dio;

  /// Where the endpoints are, without the version.
  final String path;

  /// Returns the headers for the user of a scope.
  final FutureOr<Map<String, String>> Function(DataScope scope)? headers;

  /// How many records to ask for at once. `null` leaves it to the server.
  final int? pageSize;

  /// How long every server that follows the protocol recognizes a write.
  static const Duration remembersFor = Duration(days: 30);

  /// How many writes every such server takes in one request.
  static const int maxWrites = 50;

  /// How large a request every such server takes.
  static const int _maxBytes = 1024 * 1024;

  /// Sends writes and reads changes for a [SyncEngine].
  late final SyncBackend backend = SyncBackend.batched(
    sendAll: _push,
    maxBatch: maxWrites,
    pull: _pull,
    remembersFor: remembersFor,
    acceptsGroups: true,
  );

  /// Reads changes as soon as the server says that there are some, until
  /// [ServerHints.close] is called or the client is closed.
  ///
  /// Without this, a [SyncEngine] looks at the times in its [SyncPolicy]. In a
  /// browser this does nothing, because Dio cannot read a stream there.
  ServerHints follow(SyncEngine sync) => ServerHints(this, sync);

  /// Asks what the server offers.
  Future<ServerCapabilities> capabilities({
    DataScope scope = const DataScope(),
  }) async {
    final json = await _json(
      scope,
      CancelController().signal,
      'GET',
      'capabilities',
    );
    try {
      return ServerCapabilities._(json! as Json);
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(DataFormatFailure(cause: error), stack);
    }
  }

  Future<PullPage> _pull(
    String feed,
    String? cursor,
    QueryContext context,
  ) async {
    final Object? json;
    try {
      json = await _json(
        context.scope,
        context.cancelSignal,
        'GET',
        'pull',
        query: {'feed': feed, 'cursor': ?cursor, 'limit': ?pageSize},
      );
    } on _Refused catch (refused) {
      if (refused.status == 410) return const PullPage.expired();
      throw refused.failure;
    }
    try {
      return pageFromJson(json);
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(DataFormatFailure(cause: error), stack);
    }
  }

  Future<Map<String, SendResult>> _push(
    List<OutboxEntry> entries,
    MutationContext context,
  ) async {
    final results = <String, SendResult>{};
    var next = <String, String>{};
    var size = 0;
    final requests = <Map<String, String>>[];
    for (final entry in entries) {
      final text = jsonEncode(writeToJson(entry));
      // The frame around the writes takes less than 100 bytes.
      final length = utf8.encode(text).length + 1;
      if (length > _maxBytes - 100) {
        results[entry.id] = const SendRefused('too_large');
        continue;
      }
      if (size + length > _maxBytes - 100) {
        requests.add(next);
        next = {};
        size = 0;
      }
      next[entry.id] = text;
      size += length;
    }
    if (next.isNotEmpty) requests.add(next);

    for (final (i, writes) in requests.indexed) {
      try {
        results.addAll(await _send(writes, context));
      } on SourceFailure catch (failure) {
        if (requests.length == 1 && results.isEmpty) rethrow;
        for (final id in writes.keys) {
          results[id] = SendFailed(failure);
        }
        // The others were not sent.
        final rest = failure is AccessFailure
            ? failure
            : const TransportFailure(TransportProblem.offline);
        for (final id in requests.skip(i + 1).expand((each) => each.keys)) {
          results[id] = SendFailed(rest);
        }
        break;
      }
    }
    return results;
  }

  /// Sends writes that fit in one request.
  Future<Map<String, SendResult>> _send(
    Map<String, String> writes,
    MutationContext context,
  ) async {
    final Object? json;
    try {
      json = await _json(
        context.scope,
        context.cancelSignal,
        'POST',
        'push',
        body: '{"writes":[${writes.values.join(',')}]}',
      );
    } on _Refused catch (refused) {
      if (refused.status != 413) throw refused.failure;
      // Something on the way allows less than the protocol says.
      if (writes.length == 1) {
        return {writes.keys.single: const SendRefused('too_large')};
      }
      final half = writes.length ~/ 2;
      final entries = writes.entries;
      final results = await _send(Map.fromEntries(entries.take(half)), context);
      final rest = Map.fromEntries(entries.skip(half));
      try {
        results.addAll(await _send(rest, context));
      } on SourceFailure catch (failure) {
        for (final id in rest.keys) {
          results[id] = SendFailed(failure);
        }
      }
      return results;
    }
    try {
      return resultsFromJson(json, writes.keys);
    } on Object {
      throw unclear;
    }
  }

  /// Makes a request and returns the JSON of a successful answer.
  Future<Object?> _json(
    DataScope scope,
    CancelSignal signal,
    String method,
    String endpoint, {
    Map<String, Object?>? query,
    String? body,
  }) async {
    final response = await request<String>(
      scope,
      signal,
      method,
      endpoint,
      ResponseType.plain,
      query: query,
      body: body,
    );
    final text = response.data ?? '';
    if (response.statusCode != 200) throw refusalOf(response, text);
    try {
      return jsonDecode(text);
    } on FormatException {
      // The login page of a public network, for example.
      throw unclear;
    }
  }

  /// Makes a request. Used by [ServerHints] too.
  Future<Response<T>> request<T>(
    DataScope scope,
    CancelSignal signal,
    String method,
    String endpoint,
    ResponseType type, {
    Map<String, Object?>? query,
    String? body,
  }) async {
    final headers = await this.headers?.call(scope);
    signal.throwIfCancelled();
    final cancelToken = CancelToken();
    signal.whenCancelled.then((_) => cancelToken.cancel()).ignore();
    try {
      return await dio.request<T>(
        '$path/v1/$endpoint',
        queryParameters: query,
        data: body,
        cancelToken: cancelToken,
        options: Options(
          method: method,
          responseType: type,
          headers: headers,
          contentType: body == null ? null : Headers.jsonContentType,
          // A stream is silent for longer than an answer takes.
          receiveTimeout: type == ResponseType.stream ? Duration.zero : null,
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (exception, stack) {
      signal.throwIfCancelled();
      Error.throwWithStackTrace(describeDioException(exception), stack);
    }
  }

  /// Says what an answer without a 200 means.
  ///
  /// Only an answer in the form of the protocol proves that nothing was done.
  /// Everything else is unclear, and never a reason to give up a write.
  static Exception refusalOf(Response<Object?> response, String body) {
    final status = response.statusCode ?? 0;
    if (status == 401) {
      return const AccessFailure(AccessProblem.unauthenticated);
    }
    final code = errorCodeOf(body);
    final wait = int.tryParse(response.headers.value('retry-after') ?? '');
    final failure = switch (status) {
      403 when code != null => const AccessFailure(AccessProblem.forbidden),
      429 => _transport(TransportProblem.rateLimited, status, wait),
      503 when code != null => _transport(
        TransportProblem.rateLimited,
        status,
        wait,
      ),
      _ => _transport(TransportProblem.interrupted, status, wait),
    };
    return code == null ? failure : _Refused(status, failure);
  }

  static TransportFailure _transport(
    TransportProblem problem,
    int status,
    int? wait,
  ) => TransportFailure(
    problem,
    statusCode: status,
    retryAfter: wait == null || wait < 0 ? null : Duration(seconds: wait),
  );
}

/// The server refused a request in the form of the protocol.
final class _Refused implements Exception {
  const _Refused(this.status, this.failure);

  final int status;
  final SourceFailure failure;
}

/// What a server offers.
final class ServerCapabilities {
  ServerCapabilities._(Json json)
    : receiptDays = json['receiptDays']! as int,
      maxPageSize = json['maxPageSize']! as int,
      sendsHints = json['subscribe']! as bool,
      feeds = (json['feeds']! as List<Object?>).cast<String>().toSet(),
      operations = {
        for (final item in json['operations']! as List<Object?>)
          if (item case {
            'name': final String name,
            'versions': final List<Object?> versions,
          })
            name: versions.cast<int>().toSet(),
      };

  /// How long the server recognizes a write.
  final int receiptDays;

  /// The most records in a page.
  final int maxPageSize;

  /// Whether [HeadwaterServer.follow] works.
  final bool sendsHints;

  /// The feeds.
  final Set<String> feeds;

  /// The operations, with the versions of their input that the server reads.
  final Map<String, Set<int>> operations;
}
