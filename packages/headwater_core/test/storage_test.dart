import 'package:headwater_core/headwater_core.dart';
import 'package:test/test.dart';

void main() {
  group('JsonValueCodec', () {
    JsonValueCodec<List<int>> codec({
      int version = 1,
      Object? Function(Object? json, int from)? upgrade,
    }) => JsonValueCodec(
      schema: 'numbers',
      version: version,
      toJson: (value) => value,
      fromJson: (json) => [for (final n in json! as List<Object?>) n! as int],
      upgrade: upgrade,
    );

    test('returns what it encoded', () {
      expect(codec().decode(codec().encode([1, 2]), 1), [1, 2]);
    });

    test('upgrades an older version', () {
      final next = codec(
        version: 3,
        upgrade: (json, from) => [from, ...json! as List<Object?>],
      );
      expect(next.decode('[5]', 1), [1, 5]);
      expect(next.decode('[5]', 3), [5]);
    });

    test('refuses other versions and damaged data', () {
      expect(() => codec(version: 2).decode('[1]', 1), throwsFormatException);
      final old = codec(upgrade: (json, _) => json);
      expect(() => old.decode('[1]', 2), throwsFormatException);
      expect(() => codec().decode('[1', 1), throwsFormatException);
      expect(() => codec().decode('{}', 1), throwsA(isA<TypeError>()));
    });
  });

  test('the canonical text of a scope is different for each scope', () {
    const scopes = [
      DataScope(),
      DataScope(environment: 'a'),
      DataScope(tenant: 'a'),
      DataScope(principal: 'a'),
      DataScope(partition: 'a'),
      DataScope(tenant: 'a","b'),
      DataScope(tenant: 'a', principal: 'b'),
    ];
    expect({for (final s in scopes) s.canonical}, hasLength(scopes.length));
    expect(
      const DataScope(tenant: 'a').canonical,
      const DataScope(tenant: 'a').canonical,
    );
  });

  test('a selection matches by key, start of key, or tag', () {
    final list = QueryKey(['products']);
    final one = QueryKey(['products', 1]);
    expect(KeySelection(list).matches(list, {}), isTrue);
    expect(KeySelection(list).matches(one, {}), isFalse);
    expect(KeySelection(list, exact: false).matches(one, {}), isTrue);
    expect(KeySelection(one, exact: false).matches(list, {}), isFalse);
    expect(const TagSelection({'a', 'b'}).matches(one, {'b'}), isTrue);
    expect(const TagSelection({'a'}).matches(one, {}), isFalse);
  });
}
