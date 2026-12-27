import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'fixtures.dart';
import 'runner.dart';
import 'server.dart';

/// Everything that is tested: the fixtures, and what no fixture can show.
final List<Check> allChecks = List.unmodifiable([
  ...fixtureChecks,
  const Check(
    'limits',
    'A request with 50 writes, one with 100 operations and one of 1 MiB work.',
    _limits,
  ),
  const Check(
    'strange-writes',
    'A write that makes no sense does not stop the others.',
    _strangeWrites,
  ),
  const Check(
    'same-content',
    'The order of fields and spaces do not make another write.',
    _sameContent,
  ),
  const Check(
    'same-id-of-two-users',
    'Users can choose the same ID for different writes.',
    _sameIdOfTwoUsers,
  ),
  const Check(
    'duplicates-at-once',
    'A write that arrives many times at the same time happens once.',
    _duplicatesAtOnce,
  ),
  const Check(
    'reading-while-writing',
    'A device that reads while others write misses nothing.',
    _readingWhileWriting,
  ),
  const Check(
    'reading-while-dropping',
    'A device that reads while old changes are dropped misses nothing.',
    _readingWhileDropping,
  ),
  const Check(
    'cursor-of-another',
    'A cursor works only for the user who got it.',
    _cursorOfAnother,
  ),
  const Check(
    'random-histories',
    'Devices end up with the data of the server after random work.',
    _randomHistories,
  ),
  const Check(
    'hints-of-others',
    'A device hears nothing when only the data of others changed.',
    _hintsOfOthers,
  ),
  const Check(
    'many-streams',
    '100 devices hear of a change, and connect again after a restart.',
    _manyStreams,
  ),
  const Check(
    'killed-after-answer',
    'What the server confirmed is still there after it was killed.',
    _killedAfterAnswer,
    needsCrash: true,
  ),
  const Check(
    'killed-while-writing',
    'Each write happens once, although the server is killed again and again.',
    _killedWhileWriting,
    needsCrash: true,
  ),
  const Check(
    'stream-alive',
    'A quiet stream shows that it is alive, and ends when access ends.',
    _streamAlive,
    isSlow: true,
  ),
]);

void _expect(bool isRight, String Function() message) {
  if (!isRight) throw CheckFailed(message());
}

Json _product(String id, int stock) => {
  'collection': 'products',
  'id': id,
  'value': {'id': id, 'name': 'Tea', 'price': 100, 'stock': stock, 'cost': 60},
};

Future<void> _put(TestServer server, String id, int stock) =>
    server.perform({'do': 'put', 'record': _product(id, stock)});

Json _saleOf(String write, String product, int count) => {
  'name': 'sell',
  'version': 1,
  'input': {'id': 's-$write', 'product': product, 'count': count},
};

Json _sell(String id, {String product = '1', int count = 1}) => {
  'id': id,
  'operations': [_saleOf(id, product, count)],
  'bases': <Object?>[],
};

String _keyOf(Json record) => '${record['collection']}/${record['id']}';

int _revisionOf(Json record) {
  final text = record['revision'];
  final revision = text is String ? int.tryParse(text) : null;
  if (revision == null || revision < 1) {
    throw CheckFailed('A record has no valid revision: ${jsonEncode(record)}');
  }
  return revision;
}

/// What a device knows. It takes pages and checks what holds for each of them.
final class _Device {
  _Device(this.server);

  final TestServer server;

  /// Records that exist, by collection and ID.
  final Map<String, Json> records = {};
  final Map<String, int> _revisions = {};

  /// Writes that the server said to be in the data, by record.
  final Map<String, Set<String>> named = {};
  String? cursor;
  bool isDone = false;

  /// Whether the pages contain changes. The first ones contain what exists.
  bool isFollowing = false;

  Future<void> read({int? limit}) async {
    final page = await server.pull(cursor: cursor, limit: limit);
    if (page == null) {
      _expect(cursor != null, () => 'Reading from the start answers with 410.');
      cursor = null;
      isDone = isFollowing = false;
      records.clear();
      named.clear();
      return;
    }
    final seen = <String>{};
    for (final record in page.records) {
      final key = _keyOf(record);
      seen.add(key);
      final revision = _revisionOf(record);
      _expect(
        revision >= (_revisions[key] ?? 0),
        () =>
            'The revision of $key went down from ${_revisions[key]} to '
            '$revision.',
      );
      _revisions[key] = revision;
      if (record['removed'] == true) {
        records.remove(key);
      } else {
        records[key] = record['value']! as Json;
      }
      final writes = record['writes'] as List<Object?>? ?? const [];
      named.putIfAbsent(key, () => {}).addAll(writes.cast());
    }
    cursor = page.cursor;
    isDone = !page.hasMore;
    if (isDone) isFollowing = true;
  }

  Future<void> readAll({int? limit}) async {
    var pages = 0;
    do {
      await read(limit: limit);
      _expect(pages++ < 10000, () => 'Reading does not come to an end.');
    } while (!isDone);
  }

  int revisionOf(String key) => _revisions[key] ?? 0;
}

/// Everything that the server has now.
Future<Map<String, Json>> _truth(TestServer server) async {
  final device = _Device(server);
  await device.readAll();
  return device.records;
}

void _expectSame(
  Map<String, Json> actual,
  Map<String, Json> wanted,
  String who,
) {
  for (final key in {...actual.keys, ...wanted.keys}) {
    compare(wanted[key], actual[key], {}, '$who, $key');
  }
}

Future<void> _limits(TestServer server) async {
  await _put(server, '1', 1000);
  final many = await server.push([for (var i = 0; i < 50; i++) _sell('a-$i')]);
  final group = await server.push([
    {
      'id': 'b',
      'operations': [for (var i = 0; i < 100; i++) _saleOf('b-$i', '1', 1)],
      'bases': <Object?>[],
    },
  ]);
  for (final result in [...many, ...group]) {
    _expect(result['status'] == 'applied', () => 'Not applied: $result');
  }
  final text = jsonEncode({
    'writes': [_sell('c')],
  });
  final answer = await server.request(
    'POST',
    '/v1/push',
    as: 'anna',
    text: text.padRight(1024 * 1024),
  );
  _expect(
    answer.status == 200,
    () => 'A body of 1,048,576 bytes: ${answer.status} ${answer.body}',
  );
  final stock = (await _truth(server))['products/1']!['stock'];
  _expect(stock == 849, () => 'Expected a stock of 849, got $stock.');
}

Future<void> _strangeWrites(TestServer server) async {
  await _put(server, '1', 10);
  final deep = '${'[' * 5000}${']' * 5000}';
  final operation = jsonEncode(_saleOf('x', '1', 1));
  String named(String name) => '[{"name":"$name","version":1,"input":{}}]';
  String based(String bases) => '"operations":[$operation],"bases":$bases';
  final writes = {
    '"operations":[{"name":"sell","version":1,"input":{"deep":$deep}}]': null,
    '"operations":${named('constructor')}': 'unsupported_operation',
    '"operations":${named('__proto__')}': 'unsupported_operation',
    '"operations":${named('toString')}': 'unsupported_operation',
    '"operations":[]': 'invalid_write',
    '"operations":"all"': 'invalid_write',
    '"operations":[null]': 'invalid_write',
    based('7'): 'invalid_write',
    based('[{"collection":"products","id":"1","revision":1}]'): 'invalid_write',
    based('[{"collection":"products","id":"1","revision":"1.5"}]'):
        'invalid_write',
    based('[{"collection":"products","id":"1","revision":"-1"}]'):
        'invalid_write',
  };
  final (:status, :body, headers: _) = await server.request(
    'POST',
    '/v1/push',
    as: 'anna',
    text:
        '{"writes":[${[for (final (i, write) in writes.keys.indexed) '{"id":"w-$i",$write}', jsonEncode(_sell('good'))].join(',')}]}',
  );
  final results = body is Json ? body['results'] : null;
  if (status != 200 ||
      results is! List<Object?> ||
      results.length != writes.length + 1) {
    throw CheckFailed('Expected a result for each write, got $status $body');
  }
  for (final (i, MapEntry(key: write, value: code)) in writes.entries.indexed) {
    final result = results[i]! as Json;
    _expect(
      result['status'] == 'rejected' &&
          (code == null || result['code'] == code),
      () =>
          'Expected ${code ?? 'a refusal'} for '
          '${write.length > 100 ? 'deeply nested JSON' : write}, got $result',
    );
  }
  final last = results.last! as Json;
  _expect(last['status'] == 'applied', () => 'The good write: $last');
}

Future<void> _sameContent(TestServer server) async {
  await _put(server, '1', 10);
  Future<Object?> send(String text) async =>
      (await server.request('POST', '/v1/push', as: 'anna', text: text)).body;
  final first = await send(
    '{"writes":[{"id":"w","operations":[{"name":"sell","version":1,"input":'
    '{"id":"s","product":"1","count":2}}],"bases":[]}]}',
  );
  _expect(
    first is Json &&
        first['results'] is List<Object?> &&
        jsonEncode(first).contains('"applied"'),
    () => 'Not applied: ${jsonEncode(first)}',
  );
  final second = await send(
    '{"writes": [{"bases": [], "operations": [{"input": {"count": 2, '
    '"product": "1", "id": "s"}, "version": 1, "name": "sell"}], "id": "w"}]}',
  );
  compare(first, second, {}, 'The same write in another order');
}

Future<void> _sameIdOfTwoUsers(TestServer server) async {
  await _put(server, '1', 10);
  final [first] = await server.push([_sell('w', count: 2)]);
  final [second] = await server.push([_sell('w', count: 3)], as: 'ben');
  for (final result in [first, second]) {
    _expect(result['status'] == 'applied', () => 'Not applied: $result');
  }
  final stock = (await _truth(server))['products/1']!['stock'];
  _expect(stock == 5, () => 'Expected a stock of 5, got $stock.');
}

Future<void> _duplicatesAtOnce(TestServer server) async {
  await _put(server, '1', 1000);
  for (var round = 0; round < 5; round++) {
    final answers = await Future.wait([
      for (var i = 0; i < 20; i++) server.push([_sell('w-$round', count: 3)]),
    ]);
    Json? result;
    for (final [answer] in answers) {
      if (answer['status'] == 'retry' || answer['status'] == 'unknown') {
        continue;
      }
      compare(result ??= answer, answer, {}, 'A copy of the same write');
    }
    _expect(
      result?['status'] == 'applied',
      () => 'None of 20 copies was applied: ${answers.first}',
    );
  }
  final device = _Device(server);
  await device.readAll();
  final stock = device.records['products/1']!['stock'];
  _expect(
    stock == 985,
    () => 'Five sales of 3 leave a stock of 985, but there are $stock.',
  );
  _expect(
    device.revisionOf('products/1') == 6,
    () =>
        'Expected revision 6 after five sales, got '
        '${device.revisionOf('products/1')}.',
  );
}

/// Sends writes until each has a final result.
Future<void> _pushUntilFinal(
  TestServer server,
  List<Json> writes, {
  required String as,
  bool Function()? mayFail,
}) async {
  var waiting = writes;
  final watch = Stopwatch()..start();
  while (waiting.isNotEmpty) {
    _expect(
      watch.elapsed < const Duration(seconds: 60),
      () => 'A write gets no final result.',
    );
    final List<Json> results;
    try {
      results = await server.push(waiting, as: as);
    } on Exception {
      if (mayFail == null) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      continue;
    }
    final next = <Json>[];
    for (final (i, result) in results.indexed) {
      switch (result['status']) {
        case 'applied':
          break;
        case 'retry' || 'unknown':
          next.add(waiting[i]);
        default:
          throw CheckFailed('A sale was not applied: $result');
      }
    }
    waiting = next;
    if (waiting.isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }
}

/// Anna sells the products 0 and 2, and Ben product 1. Two devices of each sell
/// [count] times, all at once.
Future<void> _sellAtOnce(TestServer server, int count) => Future.wait([
  for (var writer = 0; writer < 6; writer++)
    () async {
      final product = writer ~/ 2;
      for (var i = 0; i < count; i++) {
        await _pushUntilFinal(server, [
          _sell('$writer-$i', product: '$product'),
        ], as: product == 1 ? 'ben' : 'anna');
      }
    }(),
]);

Future<void> _putThree(TestServer server) async {
  for (var id = 0; id < 3; id++) {
    await _put(server, '$id', 1000);
  }
}

/// Reads while [work] goes on, and then to the end.
Future<void> _readDuring(
  _Device device,
  Future<void> work, [
  void Function()? check,
]) async {
  var isWorking = true;
  await Future.wait([
    work.whenComplete(() => isWorking = false),
    () async {
      while (isWorking) {
        await device.read(limit: 3);
        check?.call();
      }
    }(),
  ]);
  await device.readAll();
  check?.call();
  _expect(
    device.records.length == 123,
    () => '${device.records.length - 3} of 120 sales arrived.',
  );
  _expectSame(device.records, await _truth(device.server), 'The device');
}

Future<void> _readingWhileWriting(TestServer server) async {
  await _putThree(server);
  final device = _Device(server);
  await device.readAll();
  await _readDuring(device, _sellAtOnce(server, 20), () {
    if (!device.isFollowing) return;
    for (final product in ['0', '2']) {
      final sold =
          1000 - (device.records['products/$product']!['stock']! as int);
      final named = device.named['products/$product']?.length ?? 0;
      _expect(
        named == sold,
        () =>
            'The data of product $product has $sold writes of this user, but '
            '"writes" named $named of them.',
      );
    }
  });
}

Future<void> _readingWhileDropping(TestServer server) async {
  await _putThree(server);
  final device = _Device(server);
  var isSelling = true;
  await _readDuring(
    device,
    Future.wait([
      _sellAtOnce(server, 20).whenComplete(() => isSelling = false),
      () async {
        while (isSelling) {
          await server.perform({'do': 'forget'});
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }(),
    ]),
  );
}

Future<void> _cursorOfAnother(TestServer server) async {
  for (var i = 0; i < 3; i++) {
    await _put(server, '$i', 10);
  }
  final start = (await server.pull(limit: 1))!.cursor;
  final device = _Device(server);
  await device.readAll();
  for (final cursor in [start, device.cursor!]) {
    for (final user in ['ben', 'carl']) {
      _expect(
        await server.pull(cursor: cursor, as: user) == null,
        () => 'The cursor of anna works for $user.',
      );
    }
    _expect(
      await server.pull(cursor: cursor) != null,
      () => 'The cursor of anna does not work for anna any longer.',
    );
  }
  await server.perform({'do': 'reset'});
  _expect(
    await server.pull(cursor: device.cursor) == null,
    () => 'A cursor works although the server has other data now.',
  );
}

Future<void> _randomHistories(TestServer server) async {
  for (var seed = 0; seed < 15; seed++) {
    if (seed > 0) await server.perform({'do': 'reset'});
    try {
      await _randomHistory(server, Random(seed));
    } on CheckFailed catch (failure) {
      throw CheckFailed('History $seed: ${failure.message}');
    }
  }
}

Future<void> _randomHistory(TestServer server, Random random) async {
  final devices = [_Device(server), _Device(server)];
  // What the server must have, computed here.
  final model = <String, Json>{};
  final answers = <String, (Json write, Json result)>{};

  Future<void> sellSomething(String product) async {
    final id = 'w-${random.nextInt(15)}';
    final write = _sell(id, product: product, count: 1 + id.length % 3);
    final [result] = await server.push([write]);
    if (answers[id] case (final before, final first)?) {
      if (jsonEncode(before) == jsonEncode(write)) {
        return compare(first, result, {}, 'The repeated write $id');
      }
      return compare(
        {'id': id, 'status': 'rejected', 'code': 'id_reused'},
        result,
        {},
        'Another write with the ID $id',
      );
    }
    answers[id] = (write, result);
    final count = 1 + id.length % 3;
    final value = model['products/$product'];
    final stock = value?['stock'] as int?;
    final code = stock == null
        ? 'no_product'
        : stock < count
        ? 'sold_out'
        : null;
    if (code != null) {
      final wanted = {'id': id, 'status': 'rejected', 'code': code};
      return compare(wanted, result, {}, 'The write $id');
    }
    _expect(result['status'] == 'applied', () => 'Not applied: $result');
    model['products/$product'] = {...value!, 'stock': stock! - count};
    model['sales/s-$id'] = {'id': 's-$id', 'product': product, 'count': count};
  }

  for (var i = 0; i < 60; i++) {
    final id = '${random.nextInt(4)}';
    switch (random.nextInt(8)) {
      case 0 || 1:
        final record = _product(id, random.nextInt(20));
        await server.perform({'do': 'put', 'record': record});
        model['products/$id'] = record['value']! as Json;
      case 2:
        await server.perform({
          'do': 'remove',
          'record': {'collection': 'products', 'id': id},
        });
        model.remove('products/$id');
      case 3 || 4:
        await sellSomething(id);
      case 5:
        if (random.nextInt(4) == 0) await server.perform({'do': 'forget'});
      default:
        await devices[random.nextInt(2)].read(limit: 1 + random.nextInt(4));
    }
  }
  _expectSame(await _truth(server), model, 'The server');
  for (final device in devices) {
    await device.readAll(limit: 3);
    _expectSame(device.records, model, 'A device');
  }
}

Future<void> _hintsOfOthers(TestServer server) async {
  final anna = await server.listen('anna');
  final carl = await server.listen('carl');
  try {
    await anna.next();
    await carl.next();
    await server.perform({
      'do': 'put',
      'shop': '2',
      'record': _product('1', 1),
    });
    final event = await carl.next();
    _expect(event.event == 'changed', () => 'Carl was told $event.');
    // Whoever hears of it wrongly does so about now.
    StreamEvent? wrong;
    try {
      wrong = await anna.next(within: const Duration(milliseconds: 500));
    } on CheckFailed {
      // Nothing came, as it should be.
    }
    _expect(wrong == null, () => "Anna was told of Carl's change: $wrong");
  } finally {
    anna.close();
    carl.close();
  }
}

Future<void> _manyStreams(TestServer server) async {
  await _put(server, '1', 10);
  for (final id in ['w-1', 'w-2']) {
    final streams = await Future.wait([
      for (var i = 0; i < 100; i++) server.listen('anna'),
    ]);
    try {
      Future<void> expectAll(String name) => Future.wait([
        for (final stream in streams)
          () async {
            final event = await stream.next();
            _expect(
              event.event == name,
              () => 'Expected the event "$name", got $event.',
            );
          }(),
      ]);
      await expectAll('ready');
      await _pushUntilFinal(server, [_sell(id)], as: 'ben');
      await expectAll('changed');
    } finally {
      for (final stream in streams) {
        stream.close();
      }
    }
    if (id == 'w-1') await server.restart();
  }
}

Future<void> _killedAfterAnswer(TestServer server) async {
  await _put(server, '1', 100);
  for (var i = 0; i < 5; i++) {
    final [first] = await server.push([_sell('w-$i')]);
    _expect(first['status'] == 'applied', () => 'Not applied: $first');
    await server.restart();
    final [again] = await server.push([_sell('w-$i')]);
    compare(first, again, {}, 'The same write after a crash');
  }
  final stock = (await _truth(server))['products/1']!['stock'];
  _expect(stock == 95, () => 'Expected a stock of 95, got $stock.');
}

Future<void> _killedWhileWriting(TestServer server) async {
  const stock = 1000000;
  await _put(server, '1', stock);
  final device = _Device(server);
  await device.readAll();
  final random = Random(5);
  var isOpen = true;
  var sold = 0;
  final work = Future.wait([
    for (final (i, user) in ['anna', 'anna', 'ben'].indexed)
      () async {
        for (var j = 0; isOpen; j++) {
          final writes = [for (var k = 0; k < 3; k++) _sell('$i-$j-$k')];
          await _pushUntilFinal(server, writes, as: user, mayFail: () => true);
          sold += writes.length;
        }
      }(),
    () async {
      while (isOpen) {
        try {
          await device.read(limit: 5);
        } on CheckFailed {
          rethrow;
        } on Exception {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }
    }(),
  ]);
  final killing = () async {
    for (var i = 0; i < 6; i++) {
      await Future<void>.delayed(
        Duration(milliseconds: 50 + random.nextInt(200)),
      );
      await server.restart();
    }
  }().whenComplete(() => isOpen = false);
  await Future.wait([work, killing]);

  final truth = _Device(server);
  await truth.readAll();
  final left = truth.records['products/1']!['stock'];
  _expect(
    left == stock - sold,
    () => '$sold sales leave ${stock - sold}, but there are $left.',
  );
  _expect(
    truth.records.length == sold + 1,
    () => '${truth.records.length - 1} of $sold sales are there.',
  );
  _expect(
    truth.revisionOf('products/1') == sold + 1,
    () =>
        'Expected revision ${sold + 1}, got '
        '${truth.revisionOf('products/1')}.',
  );
  await device.readAll();
  _expectSame(device.records, truth.records, 'A device that read meanwhile');
}

Future<void> _streamAlive(TestServer server) async {
  const quiet = Duration(seconds: 35);
  final stream = await server.listen('ben');
  try {
    final ready = await stream.next();
    _expect(ready.event == 'ready', () => 'Expected "ready", got $ready.');
    // A hint is a sign of life too, but a quiet stream needs another one.
    var sign = ready;
    while (sign.event != ':') {
      sign = await stream.next(within: quiet, withComments: true);
      _expect(sign.event != 'end', () => 'The stream ended.');
    }
    await server.perform({'do': 'revoke', 'user': 'ben'});
    final watch = Stopwatch()..start();
    while ((await stream.next(within: quiet, withComments: true)).event !=
        'end') {
      _expect(
        watch.elapsed < const Duration(minutes: 1),
        () => 'The stream goes on although the user lost access.',
      );
    }
  } finally {
    stream.close();
  }
}
