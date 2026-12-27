@TestOn('browser')
library;

import 'package:async/async.dart';
import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_dio/headwater_dio.dart';
import 'package:test/test.dart';

/// Requests of a page to another origin, which a browser restricts.
void main() {
  late StreamQueue<Object?> server;
  late Dio dio;
  final cancel = CancelController();

  String name(Object? json) =>
      (json! as Map<String, Object?>)['name']! as String;
  QueryContext reading([Validators? validators]) => QueryContext(
    scope: const DataScope(),
    cancelSignal: cancel.signal,
    validators: validators,
  );
  Future<String> write(String path) => dio.sendMutation(
    MutationContext(
      scope: const DataScope(),
      cancelSignal: cancel.signal,
      operationId: 'op-1',
    ),
    path,
    data: {'name': 'Tea'},
    decode: name,
  );

  setUpAll(() async {
    server = StreamQueue(spawnHybridUri('support/browser_server.dart').stream);
    final port = await server.next;
    dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:$port'));
  });

  test('confirms a value with its validator', () async {
    final first = await dio.fetchQuery(reading(), '/item', decode: name);
    final validators = (first as Fetched<String>).info.validators;
    expect(first.value, 'Tea');
    expect(validators?.etag, '"v1"');

    final next = await dio.fetchQuery(
      reading(validators),
      '/item',
      decode: name,
    );
    expect(next, isA<NotModified<String>>());
    expect(await server.take(2), ['GET /item null', 'GET /item "v1"']);
  });

  test('sends a write with its operation ID', () async {
    expect(await write('/write'), 'Tea');
    expect(await server.next, 'POST /write op-1');
  });

  test('reads how long to wait', () async {
    await expectLater(
      dio.fetchQuery(reading(), '/busy', decode: name),
      throwsA(
        isA<TransportFailure>().having(
          (it) => it.retryAfter,
          'retry after',
          const Duration(seconds: 7),
        ),
      ),
    );
    expect(await server.next, 'GET /busy null');
  });

  // A page is not told why a request failed, so a write may have arrived.
  for (final path in ['/broken', '/closed']) {
    test('does not claim that a write to $path did nothing', () async {
      await expectLater(
        write(path),
        throwsA(
          isA<TransportFailure>().having(
            (it) => it.mayHaveBeenApplied,
            'may be applied',
            isTrue,
          ),
        ),
      );
      await server.next;
    });
  }

  test('stops when cancelled', () async {
    final result = expectLater(
      dio.fetchQuery(reading(), '/never', decode: name),
      throwsA(isA<CancelledFailure>()),
    );
    expect(await server.next, 'GET /never null');
    cancel.cancel();
    await result;
  });
}
