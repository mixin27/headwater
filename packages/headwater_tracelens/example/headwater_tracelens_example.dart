import 'package:headwater/headwater.dart';
import 'package:headwater_tracelens/headwater_tracelens.dart';
import 'package:tracelens/tracelens.dart';

Future<void> main() async {
  final lens = TraceLens.local();
  final client = DataClient(
    config: ClientConfig(observers: [TraceLensObserver(lens)]),
  );
  final rate = DataQuery<double>(
    key: QueryKey(['rate']),
    label: 'rate',
    fetcher: (_) async => 0.92,
  );
  final price = DataQuery<double>(
    key: QueryKey(['price']),
    label: 'price',
    fetcher: (_) async => 5 * await client.fetch(rate),
  );

  await lens.trace('open-cart', () => client.fetch(price));
  await client.close();
  await Future<void>.delayed(Duration.zero);

  for (final span in lens.snapshot().events) {
    print(
      '${span.span} in ${span.parent ?? '-'}: ${span.kind} '
      '${span.name ?? ''} ${span.attrs}',
    );
  }
  lens.dispose();
}
