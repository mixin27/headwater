import 'package:headwater_core/headwater_core.dart';
import 'package:test/test.dart';

enum _Color { red }

void main() {
  final throwsConfiguration = throwsA(isA<ConfigurationFailure>());

  test('nested map order does not matter, list order does', () {
    final a = QueryKey([
      'items',
      {
        'b': 1,
        'a': {'y': 2, 'x': 1},
      },
    ]);
    final b = QueryKey([
      'items',
      {
        'a': {'x': 1, 'y': 2},
        'b': 1,
      },
    ]);
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(QueryKey([1, 2]), isNot(QueryKey([2, 1])));
  });

  test('keeps types and structure apart', () {
    final keys = [
      QueryKey([1]),
      QueryKey(['1']),
      QueryKey([true]),
      QueryKey(['true']),
      QueryKey([null]),
      QueryKey(['null']),
      QueryKey(['a', 'b']),
      QueryKey(['a,b']),
      QueryKey(['a","b']),
      QueryKey([
        ['a', 'b'],
      ]),
      QueryKey([<Object?>[]]),
      QueryKey([<String, Object?>{}]),
      QueryKey([1.5]),
    ];
    expect(keys.toSet(), hasLength(keys.length));
  });

  test('whole doubles and negative zero have one form on every platform', () {
    expect(QueryKey([1.0]), QueryKey([1]));
    expect(QueryKey([-0.0]), QueryKey([0]));
  });

  test('copies its input', () {
    final filter = {'page': 1};
    final parts = <Object?>['items', filter];
    final key = QueryKey(parts);
    filter['page'] = 2;
    parts.add('extra');
    expect(
      key,
      QueryKey([
        'items',
        {'page': 1},
      ]),
    );
  });

  test('rejects values without a stable identity', () {
    final self = <Object?>[];
    self.add(self);
    for (final bad in <Object?>[
      double.nan,
      double.infinity,
      9007199254740992,
      DateTime.utc(2026),
      _Color.red,
      Object(),
      {1: 'a'},
      {'a'},
      self,
    ]) {
      expect(() => QueryKey([bad]), throwsConfiguration);
    }
    expect(() => QueryKey([]), throwsConfiguration);
    expect(QueryKey([9007199254740991]).canonical, '[9007199254740991]');
  });

  test('prefix matching compares whole parts', () {
    final key = QueryKey(['items', 'page', 2]);
    expect(key.startsWith(QueryKey(['items'])), isTrue);
    expect(key.startsWith(key), isTrue);
    expect(key.startsWith(QueryKey(['item'])), isFalse);
    expect(key.startsWith(QueryKey(['items', 'page', 2, 3])), isFalse);
  });

  test('canonical text is stable', () {
    expect(
      QueryKey([
        'é"',
        {'b': 0.5, 'a': null},
      ]).canonical,
      '["é\\"",{"a":null,"b":0.5}]',
    );
  });
}
