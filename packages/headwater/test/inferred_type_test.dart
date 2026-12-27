import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  // Dart infers `Object?` when a call is an argument of a function that takes
  // one, such as `print`.
  test('a wider inferred type does not change the type of a query', () async {
    for (final use
        in <Future<Object?> Function(DataClient, DataQuery<Object?>)>[
          (client, query) => client.fetch(query),
          (client, query) => client.fetch(query, mode: ReadMode.noStore),
          (client, query) => client.start(query).result,
          (client, query) => client.refresh(query),
          (client, query) => client.prefetch(query).outcome,
          (client, query) => client.watch(query).firstWhere((s) => s.hasValue),
        ]) {
      final h = Harness();
      final numbers = DataQuery<List<int>>(
        key: QueryKey(['numbers']),
        fetcher: (_) => [1],
      );
      await use(h.client, numbers);
      final Object wide = h.client.peek<Object?>(numbers);
      expect(wide, isA<DataSnapshot<List<int>>>());
      expect(await h.client.fetch(numbers), [1]);
    }
  });

  test('a real conflict is still reported', () async {
    final h = Harness();
    DataQuery<T> query<T>(T value) =>
        DataQuery(key: QueryKey(['x']), fetcher: (_) => value);
    await h.client.fetch(query<int>(1));
    await expectLater(
      h.client.fetch<Object?>(query<String>('a')),
      throwsA(isA<ConfigurationFailure>()),
    );
    await expectLater(
      h.client.fetch(query<num>(1)),
      throwsA(isA<ConfigurationFailure>()),
    );
  });
}
