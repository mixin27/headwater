import 'dart:io';

import 'package:dio/dio.dart';

/// Whether [exception] proves that no part of the request was sent.
///
/// Dio reports a failed connection attempt with a [SocketException]. A
/// connection that breaks later has the same type but a different error.
bool provesUnsent(DioException exception) =>
    exception.type == DioExceptionType.connectionTimeout ||
    exception.type == DioExceptionType.connectionError &&
        exception.error is SocketException;

/// Whether [exception] says that the connection broke.
///
/// Dio has no type of its own for a connection that is reset or that ends in the
/// middle of an answer. `dart:io` reports some resets as an [OSError] without an
/// exception around it.
bool saysConnectionBroke(DioException exception) => switch (exception.error) {
  SocketException() || HttpException() || TlsException() || OSError() => true,
  _ => false,
};
