/// A test suite that every HTTP adapter for headwater should pass.
///
/// It starts a local server, so it runs on the Dart VM only.
library;

import 'dart:async';
import 'dart:io';

import 'package:headwater_core/headwater_core.dart';
import 'package:test/test.dart';

/// Loads text from [url] with the adapter under test. It must throw a
/// `FormatException` while decoding if the text is `malformed`.
typedef ReadText =
    Future<FetchResult<String>> Function(Uri url, QueryContext context);

/// Sends [body] to [url] with the adapter under test, with the operation ID in
/// the `Idempotency-Key` header.
typedef WriteText =
    Future<String> Function(Uri url, String body, MutationContext context);

const _scope = DataScope();

/// Defines the suite. Call it from `main` in a test file.
void testHttpAdapter({required ReadText read, required WriteText write}) {
  group('HTTP adapter', () {
    late HttpServer server;
    late Uri url;
    late FutureOr<void> Function(HttpRequest request) handle;
    late CancelController cancel;

    setUp(() async {
      cancel = CancelController();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      url = Uri.parse('http://127.0.0.1:${server.port}/item');
      server.listen((request) => handle(request));
    });
    tearDown(() => server.close(force: true));

    QueryContext reading([Validators? validators]) => QueryContext(
      scope: _scope,
      cancelSignal: cancel.signal,
      validators: validators,
    );
    MutationContext writing() => MutationContext(
      scope: _scope,
      cancelSignal: cancel.signal,
      operationId: 'op-1',
    );

    Future<void> reply(
      HttpRequest request, {
      int status = 200,
      String body = '',
      Map<String, String> headers = const {},
    }) {
      request.response.statusCode = status;
      headers.forEach(request.response.headers.set);
      if (body.isNotEmpty) request.response.write(body);
      return request.response.close();
    }

    Future<ResponseInfo> infoFor(Map<String, String> headers) async {
      handle = (r) => reply(r, body: 'x', headers: headers);
      return (await read(url, reading()) as Fetched<String>).info;
    }

    Future<SourceFailure> readFailure() async {
      try {
        await read(url, reading());
      } on SourceFailure catch (failure) {
        return failure;
      }
      fail('The read should have failed.');
    }

    Future<SourceFailure> writeFailure() async {
      try {
        await write(url, 'body', writing());
      } on SourceFailure catch (failure) {
        return failure;
      }
      fail('The write should have failed.');
    }

    test('returns the value and its validators', () async {
      handle = (r) => reply(
        r,
        body: 'hello',
        headers: {
          'etag': '"v1"',
          'last-modified': 'Thu, 01 Jan 2026 00:00:00 GMT',
        },
      );
      final result = await read(url, reading()) as Fetched<String>;
      expect(result.value, 'hello');
      expect(result.info.validators?.etag, '"v1"');
      expect(
        result.info.validators?.lastModified,
        'Thu, 01 Jan 2026 00:00:00 GMT',
      );
      expect(result.info.storable, isTrue);
      expect(result.info.freshFor, isNull);
    });

    test('asks to confirm a cached value', () async {
      String? etag, modified;
      handle = (r) {
        etag = r.headers.value('if-none-match');
        modified = r.headers.value('if-modified-since');
        return reply(r, status: 304);
      };
      final result = await read(
        url,
        reading(const Validators(etag: 'W/"1"', lastModified: 'date')),
      );
      expect([etag, modified], ['W/"1"', 'date']);
      expect((result as NotModified<String>).info, isNull);
    });

    test('keeps the validators when a confirmation has new limits', () async {
      handle = (r) =>
          reply(r, status: 304, headers: {'cache-control': 'max-age=5'});
      final result = await read(url, reading(const Validators(etag: '"v1"')));
      final info = (result as NotModified<String>).info!;
      expect(info.validators?.etag, '"v1"');
      expect(info.freshFor, const Duration(seconds: 5));
    });

    test('reads the cache headers', () async {
      final aged = await infoFor({
        'cache-control': 'private, Max-Age=60',
        'age': '45',
      });
      expect(aged.freshFor, const Duration(seconds: 15));
      expect(aged.mustRevalidate, isFalse);
      final old = await infoFor({'cache-control': 'max-age=60', 'age': '90'});
      expect(old.freshFor, Duration.zero);
      final noStore = await infoFor({'cache-control': 'no-store'});
      expect(noStore.storable, isFalse);
      final noCache = await infoFor({'cache-control': 'no-cache'});
      expect(noCache.freshFor, Duration.zero);
      expect(noCache.mustRevalidate, isTrue);
      final strict = await infoFor({
        'cache-control': 'max-age=9, must-revalidate',
      });
      expect(strict.mustRevalidate, isTrue);
    });

    test('describes error responses', () async {
      Future<SourceFailure> forStatus(int status) {
        handle = (r) => reply(r, status: status, body: 'no');
        return readFailure();
      }

      Matcher access(AccessProblem problem) =>
          isA<AccessFailure>().having((f) => f.problem, 'problem', problem);
      Matcher transport(TransportProblem problem) =>
          isA<TransportFailure>().having((f) => f.problem, 'problem', problem);
      expect(await forStatus(401), access(AccessProblem.unauthenticated));
      expect(await forStatus(403), access(AccessProblem.forbidden));
      expect(await forStatus(408), transport(TransportProblem.timeout));
      expect(await forStatus(429), transport(TransportProblem.rateLimited));
      for (final status in [400, 404, 409, 422]) {
        expect(
          await forStatus(status),
          isA<RejectedFailure>().having((f) => f.statusCode, 'status', status),
        );
      }
      for (final status in [500, 503]) {
        expect(
          await forStatus(status),
          isA<TransportFailure>()
              .having((f) => f.problem, 'problem', TransportProblem.server)
              .having((f) => f.canRetry, 'canRetry', status == 503),
        );
      }
    });

    test('reads how long the server asks to wait', () async {
      Future<Duration?> wait(Map<String, String> headers) async {
        handle = (r) => reply(r, status: 503, headers: headers);
        return (await readFailure() as TransportFailure).retryAfter;
      }

      expect(await wait({'retry-after': '7'}), const Duration(seconds: 7));
      expect(
        await wait({
          'date': 'Thu, 01 Jan 2026 00:00:00 GMT',
          'retry-after': 'Thu, 01 Jan 2026 00:01:30 GMT',
        }),
        const Duration(seconds: 90),
      );
      expect(await wait({'retry-after': 'soon'}), isNull);
      expect(await wait({}), isNull);
    });

    test('reports a response it cannot read', () async {
      handle = (r) => reply(r, body: 'malformed');
      expect(await readFailure(), isA<DataFormatFailure>());
      expect((await writeFailure()).mayHaveBeenApplied, isTrue);
    });

    test('knows that a refused connection sent nothing', () async {
      await server.close(force: true);
      for (final failure in [await readFailure(), await writeFailure()]) {
        expect(
          failure,
          isA<TransportFailure>().having(
            (f) => f.problem,
            'problem',
            TransportProblem.offline,
          ),
        );
        expect(failure.mayHaveBeenApplied, isFalse);
      }
    });

    test('knows that a dropped connection may have sent the write', () async {
      handle = (request) async {
        await request.drain<void>();
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.destroy();
      };
      final failure = await writeFailure();
      expect(failure.mayHaveBeenApplied, isTrue);
    });

    test('stops when cancelled', () async {
      final arrived = Completer<void>();
      handle = (_) => arrived.complete();
      final result = expectLater(
        read(url, reading()),
        throwsA(isA<CancelledFailure>()),
      );
      await arrived.future;
      cancel.cancel();
      await result;

      // Nothing is sent for work that was already cancelled.
      handle = (_) => fail('A request arrived.');
      await expectLater(read(url, reading()), throwsA(isA<CancelledFailure>()));
    });

    test('sends a write once with its operation ID', () async {
      final received = <String>[];
      handle = (request) async {
        final body = await request.map(String.fromCharCodes).join();
        received.add(
          '${request.method} ${request.headers.value('idempotency-key')} $body',
        );
        await reply(request, body: 'done');
      };
      expect(await write(url, 'body', writing()), 'done');
      expect(received, ['POST op-1 body']);
    });
  });
}
