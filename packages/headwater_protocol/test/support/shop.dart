import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:headwater_protocol/headwater_protocol.dart';
import 'package:headwater_sync/headwater_sync.dart';

typedef Json = Map<String, Object?>;

/// The records and operations of the shop in the fixtures, without types of
/// their own.
final products = SyncCollection<Json>(
  name: 'products',
  id: (product) => product['id']! as String,
  toJson: (product) => product,
  fromJson: (json) => json,
);

final sales = SyncCollection<Json>(
  name: 'sales',
  id: (sale) => sale['id']! as String,
  toJson: (sale) => sale,
  fromJson: (json) => json,
);

SyncOperation<Json> _operation(
  String name,
  List<RecordChange> Function(Json input) changes,
) => SyncOperation(
  name: name,
  toJson: (input) => input,
  fromJson: (json) => json,
  changes: changes,
  inOrder: false,
);

final sell = _operation(
  'sell',
  (sale) => [
    sales.put(sale),
    products.patch(
      sale['product']! as String,
      (product) => {
        ...product,
        'stock': (product['stock']! as int) - (sale['count']! as int),
      },
    ),
  ],
);
final pay = _operation('pay', (_) => const []);
final breakDown = _operation('break', (_) => const []);
final productEdits = RecordEdits(products, onConflict: OnConflict.mergeFields);

final operations = [sell, pay, breakDown, productEdits.operation];
const feeds = [
  SyncFeed('shop', collections: {'products', 'sales'}),
];

Json sale(String id, String product, [int count = 1]) => {
  'id': id,
  'product': product,
  'count': count,
};

/// Answers requests without a network.
final class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.answer);

  FutureOr<ResponseBody> Function(RequestOptions request, String body) answer;
  final List<(RequestOptions, String)> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = requestStream == null
        ? ''
        : await utf8.decodeStream(requestStream);
    requests.add((options, body));
    return answer(options, body);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody json(
  Object? body, {
  int status = 200,
  Map<String, String> headers = const {},
}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    'content-type': ['application/json'],
    for (final MapEntry(:key, :value) in headers.entries) key: [value],
  },
);

ResponseBody refusal(int status, String code, [String? retryAfter]) => json(
  {
    'error': {'code': code},
  },
  status: status,
  headers: {'retry-after': ?retryAfter},
);

HeadwaterServer serverWith(FakeAdapter adapter, {int? pageSize}) =>
    HeadwaterServer(
      Dio()..httpClientAdapter = adapter,
      'http://test/sync/',
      headers: (scope) => {'authorization': 'Bearer ${scope.principal}'},
      pageSize: pageSize,
    );
