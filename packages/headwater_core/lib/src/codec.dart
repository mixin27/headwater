import 'dart:convert';

/// Turns values into text for storage, and back.
///
/// The stored text can come from an older version of the app, or be damaged.
/// [decode] must therefore check what it reads and throw if it does not fit.
abstract interface class ValueCodec<T> {
  /// Names the format. A stored value with another name is not read.
  String get schema;

  /// The version of the format that [encode] writes. Raise it when the format
  /// changes.
  int get version;

  /// Turns [value] into text.
  String encode(T value);

  /// Reads text that was written by [version] of this format.
  T decode(String data, int version);
}

/// Stores values as JSON.
///
/// ```dart
/// final codec = JsonValueCodec<Product>(
///   schema: 'product',
///   toJson: (product) => product.toJson(),
///   fromJson: (json) => Product.fromJson(json! as Map<String, Object?>),
/// );
/// ```
final class JsonValueCodec<T> implements ValueCodec<T> {
  /// Creates a codec.
  const JsonValueCodec({
    required this.schema,
    required this.toJson,
    required this.fromJson,
    this.version = 1,
    this.upgrade,
  });

  @override
  final String schema;

  @override
  final int version;

  /// Turns a value into something `jsonEncode` accepts.
  final Object? Function(T value) toJson;

  /// Reads the result of `jsonDecode`. It must throw if the data does not fit.
  final T Function(Object? json) fromJson;

  /// Turns JSON written by the older version `from` into the current form.
  /// Without it, values from older versions are not read.
  final Object? Function(Object? json, int from)? upgrade;

  @override
  String encode(T value) => jsonEncode(toJson(value));

  @override
  T decode(String data, int version) {
    final json = jsonDecode(data) as Object?;
    if (version == this.version) return fromJson(json);
    final upgrade = this.upgrade;
    if (upgrade == null || version > this.version) {
      throw const FormatException('The stored version is not supported.');
    }
    return fromJson(upgrade(json, version));
  }
}
