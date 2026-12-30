import 'package:dio/dio.dart';
import 'package:headwater_core/headwater_core.dart';
import 'package:http_parser/http_parser.dart';

import 'unsent_web.dart' if (dart.library.io) 'unsent_io.dart';

/// Requests that follow headwater's rules for cancellation, caching and
/// failures.
extension HeadwaterDio on Dio {
  /// Loads a value for a query. Use it with `DataQuery.withInfo`.
  ///
  /// - The request stops when [context] is cancelled.
  /// - If a cached value has an `ETag` or `Last-Modified` header, the server is
  ///   asked to confirm it instead of sending it again.
  /// - `Cache-Control` can shorten how long the value counts as fresh.
  ///
  /// Some servers want a `POST` with [data] for a read. It must change nothing
  /// there, because it can be repeated. Without [method], the one in [options]
  /// counts, or `GET`.
  ///
  /// [decode] turns the response data into the value. If it throws, the request
  /// fails with a [DataFormatFailure]. Other failures are described by
  /// [describeDioException].
  Future<FetchResult<T>> fetchQuery<T>(
    QueryContext context,
    String path, {
    required T Function(Object? data) decode,
    String? method,
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    final base = options ?? Options();
    final accepts = base.validateStatus ?? this.options.validateStatus;
    final response = await _run(
      context.cancelSignal,
      (cancelToken) => request<Object?>(
        path,
        data: data,
        queryParameters: queryParameters,
        cancelToken: cancelToken,
        options: base.copyWith(
          method: method ?? base.method ?? 'GET',
          headers: {
            ...?base.headers,
            'if-none-match': ?context.validators?.etag,
            'if-modified-since': ?context.validators?.lastModified,
          },
          validateStatus: (status) => status == 304 || accepts(status),
        ),
      ),
    );
    if (response.statusCode == 304) {
      // Without new instructions, the earlier ones still apply.
      return NotModified(
        info: response.headers['cache-control'] == null
            ? null
            : _readInfo(response.headers, context.validators),
      );
    }
    return Fetched(
      _decode(response.data, decode),
      info: _readInfo(response.headers, null),
    );
  }

  /// Sends a write.
  ///
  /// The operation ID goes in [idempotencyHeader], so a server that supports it
  /// can ignore repeats. Pass `null` to leave it out.
  ///
  /// [decode] turns the response data into the result. If it throws, the write
  /// fails with a [DataFormatFailure]. Its effect is then unknown, because the
  /// server did accept it.
  Future<R> sendMutation<R>(
    MutationContext context,
    String path, {
    required R Function(Object? data) decode,
    String method = 'POST',
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    String? idempotencyHeader = 'Idempotency-Key',
  }) async {
    final base = options ?? Options();
    final response = await _run(
      context.cancelSignal,
      (cancelToken) => request<Object?>(
        path,
        data: data,
        queryParameters: queryParameters,
        cancelToken: cancelToken,
        options: base.copyWith(
          method: method,
          headers: {...?base.headers, ?idempotencyHeader: context.operationId},
        ),
      ),
    );
    return _decode(response.data, decode);
  }
}

Future<Response<Object?>> _run(
  CancelSignal signal,
  Future<Response<Object?>> Function(CancelToken cancelToken) send,
) async {
  signal.throwIfCancelled();
  final cancelToken = CancelToken();
  signal.whenCancelled.then((_) => cancelToken.cancel()).ignore();
  try {
    return await send(cancelToken);
  } on DioException catch (exception, stack) {
    signal.throwIfCancelled();
    Error.throwWithStackTrace(describeDioException(exception), stack);
  }
}

T _decode<T>(Object? data, T Function(Object? data) decode) {
  try {
    return decode(data);
  } on Object catch (error, stack) {
    Error.throwWithStackTrace(DataFormatFailure(cause: error), stack);
  }
}

/// Says what a Dio error means for a read or a write.
///
/// A failure counts as [TransportProblem.offline], and so as safe to send
/// again, only if it is certain that nothing was sent. On the web that is never
/// certain, so a failed connection is [TransportProblem.interrupted] there.
SourceFailure describeDioException(DioException exception) {
  if (provesUnsent(exception)) {
    return TransportFailure(TransportProblem.offline, cause: exception);
  }
  switch (exception.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
      return TransportFailure(TransportProblem.timeout, cause: exception);
    case DioExceptionType.connectionError:
      return TransportFailure(TransportProblem.interrupted, cause: exception);
    case DioExceptionType.badResponse:
      final response = exception.response;
      if (response != null) return _describeResponse(response, exception);
    // Dio adds types in minor versions, so the rest is not listed.
    // ignore: no_default_cases
    default:
      if (saysConnectionBroke(exception)) {
        return TransportFailure(TransportProblem.interrupted, cause: exception);
      }
      if (exception.error is FormatException) {
        return DataFormatFailure(cause: exception);
      }
  }
  return FetchFailure(exception, exception.stackTrace);
}

SourceFailure _describeResponse(
  Response<dynamic> response,
  DioException exception,
) {
  final status = response.statusCode ?? 0;
  TransportFailure transport(TransportProblem problem) => TransportFailure(
    problem,
    statusCode: status,
    retryAfter: _readRetryAfter(response.headers),
    cause: exception,
  );
  return switch (status) {
    401 => const AccessFailure(AccessProblem.unauthenticated),
    403 => const AccessFailure(AccessProblem.forbidden),
    408 => transport(TransportProblem.timeout),
    429 => transport(TransportProblem.rateLimited),
    >= 500 => transport(TransportProblem.server),
    _ => RejectedFailure(statusCode: status, details: response.data as Object?),
  };
}

Duration? _readRetryAfter(Headers headers) {
  final text = headers['retry-after']?.first.trim();
  if (text == null) return null;
  final seconds = int.tryParse(text);
  if (seconds != null) return seconds < 0 ? null : Duration(seconds: seconds);
  final until = _readDate(text);
  if (until == null) return null;
  // Compare with the server's clock, because the device's can be wrong.
  final now = _readDate(headers['date']?.first) ?? DateTime.now();
  final wait = until.difference(now);
  return wait.isNegative ? Duration.zero : wait;
}

DateTime? _readDate(String? text) {
  if (text == null) return null;
  try {
    return parseHttpDate(text);
  } on FormatException {
    return null;
  }
}

ResponseInfo _readInfo(Headers headers, Validators? earlier) {
  final validators = Validators(
    etag: headers['etag']?.first ?? earlier?.etag,
    lastModified: headers['last-modified']?.first ?? earlier?.lastModified,
  );
  final directives = {
    for (final part
        in (headers['cache-control'] ?? const []).join(',').split(','))
      part.split('=').first.trim().toLowerCase(): part.contains('=')
          ? part.substring(part.indexOf('=') + 1).trim().replaceAll('"', '')
          : '',
  };
  final noCache = directives.containsKey('no-cache');
  final maxAge = int.tryParse(directives['max-age'] ?? '');
  final age = int.tryParse(headers['age']?.first.trim() ?? '') ?? 0;
  return ResponseInfo(
    validators: validators.isEmpty ? null : validators,
    freshFor: noCache
        ? Duration.zero
        : maxAge == null
        ? null
        : Duration(seconds: maxAge > age ? maxAge - age : 0),
    mustRevalidate: noCache || directives.containsKey('must-revalidate'),
    storable: !directives.containsKey('no-store'),
  );
}
