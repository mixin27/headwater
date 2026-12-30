@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_dio/headwater_dio.dart';
import 'package:headwater_testing/http_contract.dart';
import 'package:test/test.dart';

String _text(Object? data) {
  final text = data! as String;
  if (text == 'malformed') throw const FormatException('malformed');
  return text;
}

void main() {
  final dio = Dio();
  final plain = Options(responseType: ResponseType.plain);
  tearDownAll(dio.close);

  testHttpAdapter(
    read: (url, context) =>
        dio.fetchQuery(context, '$url', decode: _text, options: plain),
    write: (url, body, context) => dio.sendMutation(
      context,
      '$url',
      data: body,
      decode: _text,
      options: plain,
    ),
  );

  group('a connection that breaks counts as interrupted', () {
    const head = 'HTTP/1.1 200 OK\r\nContent-Length: 100\r\n';
    for (final (name, answer, isReset) in [
      ('before the answer', '', false),
      ('in the headers', head, false),
      ('in the body', '$head\r\n{"a":', false),
      ('by a reset', '', true),
      ('by a reset in the body', '$head\r\n{"a":', true),
    ]) {
      test(name, () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        server.listen((socket) {
          Future<void> breakOff() async {
            socket.write(answer);
            await socket.flush();
            // Closing with unread data or no linger time resets it.
            if (isReset) {
              socket.setRawOption(
                RawSocketOption(
                  Platform.isMacOS ? 0xffff : 1,
                  Platform.isMacOS ? 0x80 : 13,
                  Uint8List.fromList([1, 0, 0, 0, 0, 0, 0, 0]),
                ),
              );
            }
            socket.destroy();
          }

          socket.listen((_) => breakOff().ignore(), onError: (_) {});
        });
        Object? error;
        try {
          await dio.post<Object?>('http://127.0.0.1:${server.port}', data: '1');
        } on DioException catch (exception) {
          error = describeDioException(exception);
        }
        expect(
          error,
          isA<TransportFailure>()
              .having(
                (it) => it.problem,
                'problem',
                TransportProblem.interrupted,
              )
              .having((it) => it.mayHaveBeenApplied, 'may be applied', isTrue),
        );
      }, testOn: isReset ? '!windows' : null);
    }
  });

  group('with a client and a JSON API', () {
    late HttpServer server;
    late DataClient client;
    late Dio api;
    var stock = 10;
    final seen = <String>[];

    setUp(() async {
      stock = 10;
      seen.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final tag = '"$stock"';
        final body = await utf8.decodeStream(request);
        seen.add(
          '${request.method} ${request.headers.value('if-none-match')}'
          '${request.uri.path == '/page' ? ' $body' : ''}',
        );
        final response = request.response;
        response.headers.contentType = ContentType.json;
        if (request.uri.path == '/broken') {
          response.write('{"stock":');
        } else if (request.method == 'POST') {
          stock--;
          response.write('{"stock": $stock}');
        } else if (request.headers.value('if-none-match') == tag) {
          response.statusCode = 304;
        } else {
          response.headers.set('etag', tag);
          response.write('{"stock": $stock}');
        }
        await response.close();
      });
      api = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:${server.port}'));
      client = DataClient();
    });
    tearDown(() async {
      await client.close();
      api.close();
      await server.close(force: true);
    });

    int readStock(Object? data) =>
        (data! as Map<String, dynamic>)['stock']! as int;

    test('confirms, writes, invalidates and loads again', () async {
      final item = DataQuery<int>.withInfo(
        key: QueryKey(['stock']),
        tags: const {'stock'},
        fetcher: (context) =>
            api.fetchQuery(context, '/stock', decode: readStock),
      );
      final sell = DataMutation<int, int>(
        invalidatesTags: const {'stock'},
        send: (quantity, context) => api.sendMutation(
          context,
          '/sell',
          data: {'quantity': quantity},
          decode: readStock,
        ),
      );
      expect(await client.fetch(item), 10);
      expect(await client.refresh(item), 10);
      final outcome = await client.mutate(sell, 1).outcome;
      expect((outcome as MutationConfirmed<int>).value, 9);
      expect(client.peek(item).isStale, isTrue);
      expect(await client.refresh(item), 9);
      expect(seen, ['GET null', 'GET "10"', 'POST null', 'GET "10"']);
    });

    test('can read with a POST and a body', () async {
      final query = DataQuery<int>.withInfo(
        key: QueryKey(['page']),
        fetcher: (context) => api.fetchQuery(
          context,
          '/page',
          method: 'POST',
          data: {'size': 500},
          decode: readStock,
        ),
      );
      expect(await client.fetch(query), 9);
      expect(seen, ['POST null {"size":500}']);
    });

    test('reports JSON it cannot parse', () async {
      final broken = DataQuery<int>.withInfo(
        key: QueryKey(['broken']),
        fetcher: (context) =>
            api.fetchQuery(context, '/broken', decode: readStock),
      );
      await expectLater(
        client.fetch(broken),
        throwsA(isA<DataFormatFailure>()),
      );
    });
  });

  test('a reset without an exception of its own counts as interrupted', () {
    // Under load, dart:io reports some resets like this.
    final failure = describeDioException(
      DioException(
        requestOptions: RequestOptions(),
        error: const OSError('Connection reset by peer', 104),
      ),
    );
    expect(
      failure,
      isA<TransportFailure>().having(
        (failure) => failure.problem,
        'problem',
        TransportProblem.interrupted,
      ),
    );
    expect(failure.canRetry, isTrue);
  });

  test('timeouts other than connecting may have sent something', () {
    DioException of(DioExceptionType type) =>
        DioException(requestOptions: RequestOptions(), type: type);
    for (final type in [
      DioExceptionType.sendTimeout,
      DioExceptionType.receiveTimeout,
      DioExceptionType.connectionError,
      DioExceptionType.badCertificate,
      DioExceptionType.unknown,
    ]) {
      expect(
        describeDioException(of(type)).mayHaveBeenApplied,
        isTrue,
        reason: type.name,
      );
    }
    expect(
      describeDioException(
        of(DioExceptionType.connectionTimeout),
      ).mayHaveBeenApplied,
      isFalse,
    );
  });
}
