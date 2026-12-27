import 'dart:math';

import 'package:test/test.dart';

import 'support.dart';

/// Answers reads and writes at random moments, in any order.
class Server {
  Server(this.random, {required this.isVersioned});

  final Random random;
  final bool isVersioned;
  final Map<String, Article> rows = {
    for (var i = 0; i < 4; i++) '$i': Article('$i', 't', version: 1),
  };

  /// What still has to happen, such as a response on its way.
  final List<Future<void> Function()> later = [];

  Article seen(Article row) =>
      isVersioned ? row : Article(row.id, row.title, likes: row.likes);

  Article change(String id, Article Function(Article row) update) {
    final row = rows[id]!;
    return rows[id] = update(row).copyWith(version: row.version! + 1);
  }
}

void main() {
  for (final isVersioned in [true, false]) {
    test('records end as the server has them, '
        '${isVersioned ? 'with' : 'without'} revisions', () async {
      for (var seed = 0; seed < 200; seed++) {
        await _run(seed, isVersioned: isVersioned);
      }
    });
  }
}

Future<void> _run(int seed, {required bool isVersioned}) async {
  final random = Random(seed);
  final server = Server(random, isVersioned: isVersioned);
  final h = Harness();
  final lists = [h.list('a'), h.list('b')];
  final contents = [
    ['0', '1', '2'],
    ['2', '1', '3'],
  ];
  final seen = [for (final list in lists) h.watch(list)];
  final newest = <String, int>{};
  var handledReads = 0, handledWrites = 0, next = 0;
  var isReliable = false;
  final meanings = <void Function()>[];

  /// Plans what the server does with requests that arrived.
  void serve() {
    for (; handledReads < h.lists.calls.length; handledReads++) {
      final call = handledReads;
      final key = h.listNames[call];
      server.later.add(() async {
        // The server reads now, and the answer arrives later.
        final answer = [
          for (final id in contents[key == 'a' ? 0 : 1])
            server.seen(server.rows[id]!),
        ];
        server.later.add(() async {
          // Also when it was cancelled, because a server does not know.
          !isReliable && random.nextInt(10) == 0
              ? await h.lists.fail(call, offline)
              : await h.lists.succeed(call, answer);
        });
      });
    }
    for (; handledWrites < h.writes.calls.length; handledWrites++) {
      final call = handledWrites;
      final apply = meanings[call];
      final fate = random.nextInt(5);
      server.later.add(() async {
        if (fate != 0) apply();
        server.later.add(
          () => switch (fate) {
            0 => h.writes.fail(call, const RejectedFailure()),
            1 => h.writes.fail(call, StateError('no answer')),
            _ => h.writes.succeed(call, null),
          },
        );
      });
    }
  }

  void announce(Article row) => server.later.add(() async {
    h.records.commit([articles.put(server.seen(row))]);
  });

  Future<void> step() async {
    await settle();
    serve();
    if (server.later.isNotEmpty) {
      await server.later.removeAt(random.nextInt(server.later.length))();
    }
    await settle();
    serve();
    if (!isVersioned) return;
    for (final id in server.rows.keys) {
      final version = h.records.get(articles, id)?.version;
      if (version == null) continue;
      expect(
        version,
        greaterThanOrEqualTo(newest[id] ?? 0),
        reason: 'seed $seed: an older version came back',
      );
      newest[id] = version;
    }
  }

  await settle();
  for (var i = 0; i < 40; i++) {
    final id = '${random.nextInt(4)}';
    final value = ++next;
    switch (random.nextInt(6)) {
      case 0:
        h.client.refresh(lists[random.nextInt(2)]).ignore();
      case 1 || 2:
        final changesTitle = random.nextBool();
        Article change(Article x) => changesTitle
            ? x.copyWith(title: 'w$value')
            : x.copyWith(likes: value);
        meanings.add(() {
          final row = server.change(id, change);
          if (isVersioned && random.nextBool()) announce(row);
        });
        h.write([articles.patch(id, change)]);
        // Writes are sent in the order that they are made here.
        await settle();
      case 3 when isVersioned:
        // Without revisions, messages in any order cannot be put in order.
        announce(server.change(id, (x) => x.copyWith(likes: value)));
    }
    if (random.nextInt(3) != 0) await step();
  }
  Future<void> finish() async {
    do {
      await step();
    } while (server.later.isNotEmpty);
  }

  await finish();
  isReliable = true;
  for (final list in lists) {
    h.client.refresh(list, supersede: true).ignore();
  }
  await finish();
  for (final (i, list) in seen.indexed) {
    expect(list.last.valueOrNull, [
      for (final id in contents[i]) server.seen(server.rows[id]!),
    ], reason: 'seed $seed');
    expect(list.last.pendingWrites, 0, reason: 'seed $seed');
  }
}
