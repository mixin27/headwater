import 'package:dio/dio.dart';

/// Whether [exception] proves that no part of the request was sent.
///
/// Browsers do not say why a request failed, so this is never certain.
bool provesUnsent(DioException exception) => false;

/// Whether [exception] says that the connection broke. Browsers report that
/// with a type of its own.
bool saysConnectionBroke(DioException exception) => false;
