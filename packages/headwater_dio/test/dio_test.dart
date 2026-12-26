@TestOn('vm')
library;

import 'dart:io';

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
        seen.add('${request.method} ${request.headers.value('if-none-match')}');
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
