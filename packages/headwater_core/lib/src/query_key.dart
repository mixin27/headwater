import 'dart:convert';

import 'package:meta/meta.dart';

import 'failure.dart';

/// The identity of a piece of remote data.
///
/// Include everything that changes the response: the resource, filters, sort
/// order, language and page.
///
/// ```dart
/// QueryKey(['products', {'category': 'drinks', 'page': 2}]);
/// ```
///
/// Parts can be `null`, booleans, numbers, strings, and lists or string-keyed
/// maps of those. Keys are copied and compared by content. Map order does not
/// matter, list order does. `1` and `'1'` differ, while `1` and `1.0` are equal
/// so that keys match on every platform.
///
/// Never put tokens or passwords in a key.
@immutable
final class QueryKey {
  /// Creates a key. Throws a [ConfigurationFailure] if [parts] is empty or
  /// holds an unsupported value.
  factory QueryKey(List<Object?> parts) {
    if (parts.isEmpty) {
      throw const ConfigurationFailure('A query key needs at least one part.');
    }
    return QueryKey._(List.unmodifiable(parts.map((p) => _encode(p, 0))));
  }

  QueryKey._(this._parts) : canonical = '[${_parts.join(',')}]';

  static const int _maxDepth = 32;
  static const int _maxSafeInteger = 9007199254740991;

  final List<String> _parts;

  /// A stable text form, the same on every platform and in every run.
  ///
  /// It contains the key's values, so do not log it.
  final String canonical;

  /// Returns a longer key that starts with this one.
  QueryKey append(List<Object?> parts) => QueryKey._(
    List.unmodifiable([..._parts, ...parts.map((p) => _encode(p, 0))]),
  );

  /// Whether this key begins with all the parts of [prefix].
  bool startsWith(QueryKey prefix) {
    if (prefix._parts.length > _parts.length) return false;
    for (var i = 0; i < prefix._parts.length; i++) {
      if (prefix._parts[i] != _parts[i]) return false;
    }
    return true;
  }

  static String _encode(Object? value, int depth) {
    if (depth > _maxDepth) {
      throw const ConfigurationFailure(
        'A query key is nested too deeply or contains itself.',
      );
    }
    switch (value) {
      case null:
        return 'null';
      case bool():
        return value ? 'true' : 'false';
      case num():
        return _encodeNumber(value);
      case String():
        return jsonEncode(value);
      case List<Object?>():
        return '[${value.map((v) => _encode(v, depth + 1)).join(',')}]';
      case Map<Object?, Object?>():
        final entries = <String, String>{};
        for (final MapEntry(:key, value: item) in value.entries) {
          if (key is! String) {
            throw const ConfigurationFailure(
              'Maps in a query key need string keys.',
            );
          }
          entries[key] = _encode(item, depth + 1);
        }
        final names = entries.keys.toList()..sort();
        return '{${names.map((n) => '${jsonEncode(n)}:${entries[n]}').join(',')}}';
      case DateTime():
        throw const ConfigurationFailure(
          'Dates are ambiguous in a query key. Use '
          'date.toUtc().toIso8601String().',
        );
      default:
        throw ConfigurationFailure(
          'A query key cannot hold ${value.runtimeType}. Use strings, numbers, '
          'booleans, null, lists and maps. For an enum, use its name.',
        );
    }
  }

  static String _encodeNumber(num value) {
    if (!value.isFinite) {
      throw const ConfigurationFailure(
        'A query key cannot hold infinity or NaN.',
      );
    }
    if (value != value.truncateToDouble() && value is! int) return '$value';
    if (value.abs() > _maxSafeInteger) {
      throw const ConfigurationFailure(
        'Whole numbers above 2^53 - 1 are not exact on every platform. '
        'Use a string.',
      );
    }
    return '${value.toInt()}';
  }

  @override
  bool operator ==(Object other) =>
      other is QueryKey && other.canonical == canonical;

  @override
  int get hashCode => canonical.hashCode;

  /// Leaves the values out, because they can be private.
  @override
  String toString() => 'QueryKey(${_parts.length} parts)';
}
