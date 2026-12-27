import 'dart:convert';

import 'package:headwater_server/src/json.dart';
import 'package:test/test.dart';

/// JSON, and what the server for Node.js computes for it. Both have to agree, or
/// they cannot use the same database.
const digests = <String, String>{
  r'''null''': 'dCNOmK_nSY-12vHzasLXiswzlGT5UHA7jAGYkvmCuQs',
  r'''[]''': 'T1PNoYwrqgwDVLtfmj7L5e0Sq02OEbqHPC8RFhICuUU',
  r'''{"b":1,"a":[true,null,"x"]}''':
      'VKZUFa03AiiFGh2ksxtv1C3FixmlDTXK51kyX3OIzmQ',
  r'''[1.0,2.50,-0,0.0,1e3,1e21,1e-7,0.000001,123456789012345680000,9007199254740993,9223372036854775807,1e999,-1.5e-9]''':
      '9qUApHhrrDeFKGZC1-BkBlhCOyMCZ948VhdZJDD8Tvs',
  r'''{"é":"ü\u2028\ud800","\ud83d\ude00":1,"\uffff":2,"Z":"\u007f\u0001\"\\/"}''':
      'In9_lv8S-qE5Huk4QxlJPte6HZ33DPM-Jy4x3wEugLM',
};

void main() {
  for (final MapEntry(key: text, value: digest) in digests.entries) {
    test('the digest of $text is the same as in Node.js', () {
      expect(digestOf(jsonDecode(text)), digest);
    });
  }

  test('JSON that is nested too deeply has no digest', () {
    final deep = '${'[' * 5000}${']' * 5000}';
    expect(() => digestOf(jsonDecode(deep)), throwsFormatException);
  });
}
