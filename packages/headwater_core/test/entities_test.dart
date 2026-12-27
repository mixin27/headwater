import 'package:headwater_core/headwater_core.dart';
import 'package:test/test.dart';

void main() {
  DataValue<String> Function(DataValue<String>) add(String text) =>
      (value) => value is Present<String> ? Present(value.value + text) : value;
  const base = Present('-');

  test('edits apply in the order they were made', () {
    final edits = EditStack<String>()
      ..add('a', add('A'))
      ..add('b', add('B'));
    expect(edits.apply(base), const Present('-AB'));
    expect(edits.pending, {'a', 'b'});
    edits.remove('a');
    expect(edits.apply(base), const Present('-B'));
    edits.remove('b');
    expect(edits.isEmpty, isTrue);
    expect(edits.apply(base), base);
  });

  test('a confirmed edit is folded in only when nothing is before it', () {
    final edits = EditStack<String>()
      ..add('a', add('A'))
      ..add('b', add('B'))
      ..settle('b', confirmed: true, at: 1);
    expect(edits.fold(base), base);
    expect(edits.pending, {'a'});
    edits.settle('a', confirmed: true, at: 2);
    expect(edits.fold(base), const Present('-AB'));
    expect(edits.isEmpty, isTrue);
  });

  test('only a load that began later replaces answered edits', () {
    final edits = EditStack<String>()
      ..add('a', add('A'))
      ..add('b', add('B'))
      ..settle('a', confirmed: false, at: 5);
    expect(edits.fold(base), base, reason: 'nobody knows if it was applied');
    expect(edits.pending, contains('a'));
    edits.accept(4);
    expect(edits.apply(base), const Present('-AB'));
    edits.accept(6);
    expect(edits.apply(base), const Present('-B'));
  });

  test('edits of absent values stay absent', () {
    final edits = EditStack<String>()..add('a', add('A'));
    expect(edits.apply(const Absent()), const Absent<String>());
  });

  test('appending to a key', () {
    final key = QueryKey(['list', 1]);
    final page = key.append(['after', null]);
    expect(page, QueryKey(['list', 1, 'after', null]));
    expect(page.startsWith(key), isTrue);
    expect(() => key.append([Object()]), throwsA(isA<Object>()));
  });
}
