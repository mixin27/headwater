import 'dart:collection';

/// A list that cannot change and is cheap to copy with a few items replaced,
/// because copies share the parts that are equal.
final class SharedList<E> extends ListBase<E> {
  SharedList._(this._chunks, this.length);

  /// Copies [items].
  factory SharedList(List<E> items) => SharedList._([
    for (var start = 0; start < items.length; start += _size)
      items.sublist(
        start,
        start + _size < items.length ? start + _size : items.length,
      ),
  ], items.length);

  static const _size = 256;

  final List<List<E>> _chunks;

  @override
  final int length;

  @override
  set length(int value) => _refuse();

  @override
  E operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return _chunks[index ~/ _size][index % _size];
  }

  @override
  void operator []=(int index, E value) => _refuse();

  @override
  void add(E element) => _refuse();

  /// Returns a copy with other items at some places.
  SharedList<E> replace(Map<int, E> items) {
    final chunks = [..._chunks];
    final copied = <int>{};
    items.forEach((index, item) {
      final chunk = index ~/ _size;
      if (copied.add(chunk)) chunks[chunk] = [...chunks[chunk]];
      chunks[chunk][index % _size] = item;
    });
    return SharedList._(chunks, length);
  }

  static Never _refuse() =>
      throw UnsupportedError('This list cannot be changed. Copy it first.');
}
