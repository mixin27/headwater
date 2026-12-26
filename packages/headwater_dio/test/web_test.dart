@TestOn('js')
library;

import 'package:dio/dio.dart';
import 'package:headwater_core/headwater_core.dart';
import 'package:headwater_dio/headwater_dio.dart';
import 'package:test/test.dart';

void main() {
  test('a failed connection in a browser is never called unsent', () {
    for (final type in [
      DioExceptionType.connectionError,
      DioExceptionType.connectionTimeout,
    ]) {
      final failure = describeDioException(
        DioException(requestOptions: RequestOptions(), type: type),
      );
      expect(failure, isA<TransportFailure>());
      expect(failure.mayHaveBeenApplied, isTrue);
    }
  });
}
