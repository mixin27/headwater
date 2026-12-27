import 'dart:async';

/// What one part of a client holds right now, for tools that show it.
///
/// It never holds keys, scopes, values or error text. Texts in it are names
/// that a developer gave in code, type names, or fixed words.
final class Inspection {
  /// Describes the part called [name].
  const Inspection(this.name, {this.facts = const {}, this.items = const []});

  /// The part, such as `queries`.
  final String name;

  /// Numbers, texts and booleans about the whole part.
  final Map<String, Object> facts;

  /// The things in it, such as one map for each query.
  final List<Map<String, Object>> items;
}

/// Something that can say what it holds.
abstract interface class Inspectable {
  /// Describes the current state. It must not change anything.
  FutureOr<Inspection> inspect();
}
