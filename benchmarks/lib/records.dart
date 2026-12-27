import 'dart:math';

import 'package:headwater/headwater.dart';
import 'package:headwater_entities/headwater_entities.dart';

import 'report.dart';

typedef Price = ({int id, int amount});

/// Changes one of [count] records at a time while a screen shows 20 of them.
Future<Report> measureRecords({required int count, int changes = 2000}) async {
  final report = Report();
  final prices = EntityType<Price>('price', id: (price) => price.id);
  final records = EntityStore();
  final client = DataClient(config: ClientConfig(entities: records));
  final query = DataQuery<List<Price>>(
    key: QueryKey(['prices']),
    fetcher: (_) => [for (var i = 0; i < count; i++) (id: i, amount: 0)],
    entities: prices.list,
  );
  final loading = Stopwatch()..start();
  var updates = 0;
  final list = client.watch(query).listen((_) => updates++);
  await client.fetch(query);
  report
    ..add('records', count)
    ..add('first load', '${loading.elapsedMilliseconds} ms');

  final events = List.filled(20, 0);
  final rows = [
    for (var i = 0; i < 20; i++)
      records.watch(prices, i).listen((_) => events[i]++),
  ];
  await Future<void>.delayed(Duration.zero);
  events.fillRange(0, 20, 0);
  updates = 0;

  final random = Random(1);
  final expected = List.filled(20, 0);
  final times = <int>[];
  var before = client.peek(query).valueOrNull!;
  var others = 0;
  for (var i = 1; i <= changes; i++) {
    final id = i.isEven ? random.nextInt(20) : random.nextInt(count);
    if (id < 20) expected[id]++;
    final watch = Stopwatch()..start();
    records.commit([prices.put((id: id, amount: i))]);
    final after = client.peek(query).valueOrNull!;
    times.add(watch.elapsedMicroseconds);
    await Future<void>.delayed(Duration.zero);
    // A few places are enough, because the whole list would take long.
    for (var n = 0; n < 50; n++) {
      final other = random.nextInt(count);
      if (other != id && !identical(before[other], after[other])) others++;
    }
    if (after[id].amount != i) others++;
    before = after;
  }

  final copies = <int>[];
  for (var i = 0; i < 50; i++) {
    final watch = Stopwatch()..start();
    List.of(before, growable: false);
    copies.add(watch.elapsedMicroseconds);
  }
  report
    ..add('changes', changes)
    ..time('one change', times)
    ..time('copying the whole list, to compare', copies)
    ..check('the list reported each change once', updates == changes)
    ..check('no other record changed', others == 0)
    ..check(
      'only changed rows were told',
      Iterable<int>.generate(20).every((i) => events[i] == expected[i]),
    );
  for (final row in rows) {
    await row.cancel();
  }
  await list.cancel();
  await client.close();
  report.check('nothing stays after closing', records.length == 0);
  return report;
}
