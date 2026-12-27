import 'dart:convert';

import 'package:crypto/crypto.dart';

/// A JSON object, as `jsonDecode` returns it.
typedef Json = Map<String, Object?>;

const _maxDepth = 200;

final _name = RegExp(r'^[^\u0000-\u001f]{1,128}$');
final _recordId = RegExp(r'^[^\u0000]{1,256}$');

/// Whether [value] can be a name or the ID of a write.
bool isName(Object? value) => value is String && _name.hasMatch(value);

/// Whether [value] can be the ID of a record.
bool isRecordId(Object? value) => value is String && _recordId.hasMatch(value);

/// A copy as a device will read it, and safe from later changes.
Json copyJson(Json value) => jsonDecode(jsonEncode(value)) as Json;

/// Text that is equal for equal JSON, whatever the order of the fields.
///
/// It is the same as in the server for Node.js, so that both can use one
/// database. Numbers therefore look as in JavaScript.
void _writeCanonical(Object? value, StringBuffer out, int depth) {
  if (depth > _maxDepth) {
    throw const FormatException('The JSON is nested too deeply.');
  }
  switch (value) {
    case List<Object?>():
      out.write('[');
      for (final (i, each) in value.indexed) {
        if (i > 0) out.write(',');
        _writeCanonical(each, out, depth + 1);
      }
      out.write(']');
    case Map<String, Object?>():
      out.write('{');
      for (final (i, name) in (value.keys.toList()..sort()).indexed) {
        if (i > 0) out.write(',');
        out.write('${jsonEncode(name)}:');
        _writeCanonical(value[name], out, depth + 1);
      }
      out.write('}');
    case num():
      out.write(_numberText(value.toDouble()));
    default:
      out.write(jsonEncode(value));
  }
}

String _numberText(double value) {
  if (!value.isFinite) return 'null';
  if (value == 0) return '0';
  final text = '$value';
  return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
}

/// Identifies the content of a write.
String digestOf(Object? value) {
  final text = StringBuffer();
  _writeCanonical(value, text, 0);
  final bytes = sha256.convert(utf8.encode('$text')).bytes;
  return base64Url.encode(bytes).replaceAll('=', '');
}
