import 'package:headwater_core/headwater_core.dart';
import 'package:test/test.dart';

void main() {
  test('only failures that prove nothing happened are safe to resend', () {
    const safe = [
      TransportFailure(TransportProblem.offline),
      TransportFailure(TransportProblem.rateLimited),
      AccessFailure(AccessProblem.unauthenticated),
      AccessFailure(AccessProblem.forbidden),
      RejectedFailure(statusCode: 422),
    ];
    const unsafe = [
      TransportFailure(TransportProblem.timeout),
      TransportFailure(TransportProblem.interrupted),
      TransportFailure(TransportProblem.server, statusCode: 503),
      DataFormatFailure(),
      FetchFailure('x', StackTrace.empty),
    ];
    expect(safe.map((f) => f.mayHaveBeenApplied), everyElement(isFalse));
    expect(unsafe.map((f) => f.mayHaveBeenApplied), everyElement(isTrue));
  });

  test('only temporary problems are retried', () {
    bool server(int? status) =>
        TransportFailure(TransportProblem.server, statusCode: status).canRetry;
    expect([502, 503, 504, null].map(server), everyElement(isTrue));
    expect([500, 501, 507].map(server), everyElement(isFalse));
    expect(const TransportFailure(TransportProblem.offline).canRetry, isTrue);
    expect(const RejectedFailure(statusCode: 404).canRetry, isFalse);
    expect(const DataFormatFailure().canRetry, isFalse);
  });

  test('text forms leave out causes, codes and details', () {
    const secret = 'SENTINEL-42';
    const failures = <DataFailure>[
      TransportFailure(TransportProblem.server, cause: secret),
      RejectedFailure(statusCode: 400, code: secret, details: secret),
      DataFormatFailure(cause: secret),
      FetchFailure(secret, StackTrace.empty),
    ];
    for (final failure in failures) {
      expect('$failure', isNot(contains(secret)));
    }
  });
}
