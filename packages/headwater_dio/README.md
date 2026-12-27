# headwater_dio

Connects [headwater](https://pub.dev/packages/headwater) to
[Dio](https://pub.dev/packages/dio).

```dart
import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_dio/headwater_dio.dart';

final dio = Dio(BaseOptions(baseUrl: 'https://api.example.com'));

final products = DataQuery<List<Product>>.withInfo(
  key: QueryKey(['products']),
  fetcher: (context) =>
      dio.fetchQuery(context, '/products', decode: parseProducts),
);

final sell = DataMutation<Sale, Receipt>(
  send: (sale, context) => dio.sendMutation(
    context,
    '/sales',
    data: sale.toJson(),
    decode: parseReceipt,
  ),
);
```

## Reads

- Requests stop when nobody needs them anymore.
- If the server sent an `ETag` or `Last-Modified` header, the next request asks
  whether the value changed. A `304` answer keeps the cached value.
- `Cache-Control` can shorten how long a value is fresh. `no-store`, `no-cache`,
  `max-age` and `must-revalidate` are followed. `Expires` and `Vary` are not.

## Writes

`sendMutation` sends the operation ID in an `Idempotency-Key` header. Change the
name with `idempotencyHeader`, or pass `null` to leave it out.

## Failures

| Response | Failure |
|---|---|
| 401, 403 | `AccessFailure` |
| 408, 429, 5xx | `TransportFailure`, with the wait from `Retry-After` |
| Other errors | `RejectedFailure`, with the response data in `details` |
| Data that `decode` cannot read | `DataFormatFailure` |
| No connection | `TransportFailure` |

A write counts as "not sent" only when that is certain, which means that no
connection was made. Browsers do not reveal this, so on the web a write without
a connection is reported as uncertain.

This relies on how Dio's default adapter reports errors. With another adapter,
check that a connection that breaks after sending is not reported as a failed
connection attempt.

Set `connectTimeout` and `receiveTimeout` in Dio, shorter than your query's
`timeout`, so that a slow request can be retried.

Retry and cache interceptors are not needed, and would repeat work that
headwater already does. A retry interceptor could also send a write twice.

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
