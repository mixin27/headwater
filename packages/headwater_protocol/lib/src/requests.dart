import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_dio/headwater_dio.dart';

import 'messages.dart';
import 'server.dart';

/// Makes a request to [server] for the user of [scope].
Future<Response<T>> requestFrom<T>(
  HeadwaterServer server,
  DataScope scope,
  CancelSignal signal,
  String method,
  String endpoint,
  ResponseType type, {
  Map<String, Object?>? query,
  String? body,
}) async {
  final headers = await server.headers?.call(scope);
  signal.throwIfCancelled();
  final cancelToken = CancelToken();
  signal.whenCancelled.then((_) => cancelToken.cancel()).ignore();
  try {
    return await server.dio.request<T>(
      '${server.path}/v1/$endpoint',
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
Exception refusalOf(Response<Object?> response, String body) {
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
  return code == null ? failure : Refused(status, failure);
}

TransportFailure _transport(TransportProblem problem, int status, int? wait) =>
    TransportFailure(
      problem,
      statusCode: status,
      retryAfter: wait == null || wait < 0 ? null : Duration(seconds: wait),
    );

/// The server refused a request in the form of the protocol.
final class Refused implements Exception {
  /// Creates the refusal.
  const Refused(this.status, this.failure);

  /// The status of the answer.
  final int status;

  /// What it means for the caller.
  final SourceFailure failure;
}
