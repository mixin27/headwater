import 'dart:convert';

import 'fixtures.g.dart';
import 'runner.dart';
import 'server.dart';

/// The fixtures of the protocol as checks.
final List<Check> fixtureChecks = [
  for (final MapEntry(key: name, value: text) in fixtures.entries)
    _toCheck(name, jsonDecode(text) as Json),
];

Check _toCheck(String name, Json fixture) => Check(
  name,
  fixture['about']! as String,
  (server) => _follow(server, fixture),
);

Future<void> _follow(TestServer server, Json fixture) async {
  final saved = <String, Object?>{};
  EventReader? events;
  try {
    for (final record in fixture['seed'] as List<Object?>? ?? const []) {
      await server.perform({'do': 'put', 'record': record});
    }
    for (final (i, each) in (fixture['steps']! as List<Object?>).indexed) {
      final step = each! as Json;
      final where = 'Step ${i + 1}';
      switch (step) {
        case {'do': 'restart'}:
          await server.restart();
        case {'do': _}:
          await server.perform(step);
        case {
          'listen': {'feeds': [final String feed]},
          'as': final String user,
        }:
          events = await server.listen(user, feed: feed);
        case {'events': final List<Object?> expected}:
          for (final event in expected) {
            final (event: name, :data) = await events!.next();
            compare(event, {'event': name, 'data': data}, saved, where);
          }
        case {'request': final Json request, 'response': final Json response}:
          await _ask(
            server,
            step['as'] as String?,
            request,
            response,
            saved,
            i,
          );
        default:
          throw StateError('$where of the fixture is not known.');
      }
    }
  } finally {
    events?.close();
  }
}

Future<void> _ask(
  TestServer server,
  String? as,
  Json request,
  Json response,
  Map<String, Object?> saved,
  int step,
) async {
  final method = request['method']! as String;
  final path = request['path']! as String;
  final body = request['body'];
  final answer = await server.request(
    method,
    path,
    as: as,
    query: {
      for (final MapEntry(:key, :value)
          in (request['query'] as Json? ?? const {}).entries)
        key: '${_fill(value, saved)}',
    },
    headers: (request['headers'] as Json?)?.cast<String, String>(),
    text:
        request['text'] as String? ??
        (body == null ? null : jsonEncode(_fill(body, saved))),
  );
  final where = 'Step ${step + 1}, $method $path';
  if (answer.status != response['status']) {
    throw CheckFailed(
      '$where: expected the status ${response['status']}, got '
      '${answer.status} with ${jsonEncode(answer.body)}',
    );
  }
  final cache = answer.headers.value('cache-control');
  if (cache == null || !cache.contains('no-store')) {
    throw CheckFailed(
      '$where: the header "Cache-Control: no-store" is missing',
    );
  }
  compare(response['body'], answer.body, saved, where);
}

/// Puts saved texts in place of `$use`.
Object? _fill(Object? value, Map<String, Object?> saved) => switch (value) {
  {r'$use': final String name} => saved[name],
  Json() => {
    for (final MapEntry(key: name, value: inner) in value.entries)
      name: _fill(inner, saved),
  },
  List<Object?>() => [for (final each in value) _fill(each, saved)],
  _ => value,
};

/// Fails if [actual] is not what a fixture expects at [where].
void compare(
  Object? expected,
  Object? actual,
  Map<String, Object?> saved,
  String where,
) {
  Never fail(Object? wanted) => throw CheckFailed(
    '$where: expected ${jsonEncode(wanted)}, got ${jsonEncode(actual)}',
  );
  switch (expected) {
    case {r'$save': final String name}:
      if (actual is! String || actual.isEmpty) fail('some text');
      saved[name] = actual;
    case {r'$use': final String name}:
      if (actual != saved[name]) fail(saved[name]);
    case {r'$any': final String type}:
      if (type == 'number' ? actual is! num : actual is! bool) fail('a $type');
    case Json():
      if (actual is! Json) fail(expected);
      for (final name in {...expected.keys, ...actual.keys}) {
        final inner = '$where.$name';
        if (!actual.containsKey(name)) {
          throw CheckFailed('$inner: is missing');
        }
        if (!expected.containsKey(name)) {
          throw CheckFailed(
            '$inner: is not expected, but there is ${jsonEncode(actual[name])}',
          );
        }
        final isRecords = name == 'records' || name == 'writes';
        compare(
          isRecords ? _sorted(expected[name]) : expected[name],
          isRecords ? _sorted(actual[name]) : actual[name],
          saved,
          inner,
        );
      }
    case List<Object?>():
      if (actual is! List<Object?>) fail(expected);
      for (var i = 0; i < expected.length && i < actual.length; i++) {
        compare(expected[i], actual[i], saved, '$where[$i]');
      }
      if (actual.length != expected.length) {
        throw CheckFailed(
          '$where: expected ${expected.length} entries, got ${actual.length}: '
          '${jsonEncode(actual)}',
        );
      }
    default:
      if (actual != expected) fail(expected);
  }
}

/// Records and the IDs of writes have no order.
Object? _sorted(Object? list) {
  if (list is! List<Object?>) return list;
  String keyOf(Object? each) =>
      each is Json ? '${each['collection']} ${each['id']}' : '$each';
  return [...list]..sort((a, b) => keyOf(a).compareTo(keyOf(b)));
}
