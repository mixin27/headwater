import 'dart:math';

import 'package:test/test.dart';

import 'support/harness.dart';

/// A server with a numbered list of changes. Each adds to one of four counters.
class _Server {
  final List<(int id, int amount)> log = [];

  int get head => log.length;

  /// The counters after the first [count] changes.
  Map<int, int> at(int count) {
    final result = <int, int>{};
    for (final (id, amount) in log.take(count)) {
      result[id] = (result[id] ?? 0) + amount;
    }
    return result;
  }
}

/// Runs a topic over a network that loses, repeats and reorders messages, with
/// loads from a database copy that can be behind. Returns what went wrong.
Future<String?> _run(int seed, LiveDelivery delivery) async {
  final random = Random(seed);
  final isLatest = delivery == LiveDelivery.latest;
  final h = Harness();
  final server = _Server();
  final canResume = random.nextBool();
  final source = FakeLiveSource<int>(
    canResume: canResume,
    canPause: random.nextBool(),
  );
  final loads = FakeSource<LiveSnapshot<Map<int, int>>>();
  final view = LiveView<Map<int, int>, int>(
    key: QueryKey(const ['counters']),
    source: source,
    delivery: delivery,
    load: loads.fetch,
    apply: (value, events) {
      final next = {...value};
      for (final event in events) {
        final id = event.id! as int;
        next[id] = isLatest ? event.data : (next[id] ?? 0) + event.data;
      }
      return next;
    },
    policy: const LivePolicy(maxEvents: 12, maxRecoveries: 3),
  );

  final log = <String>[];
  String? problem;
  void report(String text) => problem ??= 'seed $seed: $text';
  bool same(Map<int, int> a, Map<int, int> b) =>
      a.length == b.length && a.keys.every((id) => a[id] == b[id]);

  // The newest position that reached the topic on its current connection.
  var delivered = 0;
  var last = -1;

  void check(LiveState<Map<int, int>> state) {
    final value = state.valueOrNull;
    if (value == null) return;
    final position = state.position!;
    if (position < last) report('went back from $last to $position');
    last = position;
    // Newest values may run ahead while something is missing.
    if (isLatest && !state.isCurrent) return;
    if (!same(value, server.at(position))) {
      report('$value at $position, expected ${server.at(position)}');
    }
  }

  h.hub.watch(view).listen(check);
  await settle();

  LiveEvent<int> event(int position) {
    final (id, amount) = server.log[position - 1];
    return LiveEvent(
      isLatest ? server.at(position)[id]! : amount,
      id: id,
      position: position,
    );
  }

  void deliver(FakeLiveConnection<int> connection, int position) {
    log.add('deliver $position');
    connection.send(event(position));
    if (identical(connection, source.last) && connection.isOpen) {
      delivered = max(delivered, position);
    }
  }

  final ready = <FakeLiveConnection<int>>{};
  final onTheWay = <(FakeLiveConnection<int>, int)>[];

  void confirm(FakeLiveConnection<int> connection) {
    final after = connection.request.after;
    final resumes = canResume && after != null && random.nextInt(4) > 0;
    log.add('ready at ${server.head}${resumes ? ', resumes $after' : ''}');
    connection.ready(
      position: random.nextBool() || resumes ? server.head : null,
      resumed: resumes,
    );
    ready.add(connection);
    if (resumes) {
      for (var i = after + 1; i <= server.head; i++) {
        onTheWay.add((connection, i));
      }
    }
  }

  Future<void> answer({required bool well}) async {
    final open = [
      for (final (i, call) in loads.calls.indexed)
        if (!call.isFinished) i,
    ];
    if (open.isEmpty) return;
    final index = open[random.nextInt(open.length)];
    if (!well && random.nextInt(4) == 0) {
      log.add('load $index fails');
      return loads.fail(index, offline);
    }
    final through = well
        ? server.head
        : max(0, server.head - random.nextInt(4));
    log.add('load $index has $through');
    await loads.succeed(
      index,
      LiveSnapshot(server.at(through), through: through),
    );
  }

  for (var step = 0; step < 150 && problem == null; step++) {
    final connection = source.last;
    switch (random.nextInt(12)) {
      case 0 || 1 || 2 || 3:
        server.log.add((random.nextInt(4), 1 + random.nextInt(9)));
        if (ready.contains(connection) && random.nextInt(8) > 0) {
          onTheWay.add((connection, server.head));
          if (random.nextInt(6) == 0) onTheWay.add((connection, server.head));
        }
      case 4 || 5 || 6 when onTheWay.isNotEmpty:
        // Usually the oldest, sometimes any other.
        final index = random.nextInt(5) == 0
            ? random.nextInt(onTheWay.length)
            : 0;
        final (from, position) = onTheWay.removeAt(index);
        deliver(from, position);
      case 7 when !ready.contains(connection) && connection.isOpen:
        confirm(connection);
      case 8:
        await answer(well: false);
      case 9 when random.nextInt(4) == 0:
        log.add('drop');
        connection.drop();
      case 10 || 11:
        final time = Duration(milliseconds: random.nextInt(400));
        log.add('advance ${time.inMilliseconds}');
        await h.advance(time);
      default:
        continue;
    }
    await settle();
    final state = h.hub.peek(view);
    final stats = h.hub.stats[view.key]!;
    if (state.status == LiveStatus.live &&
        state.position! + stats.waitingEvents < delivered &&
        !isLatest) {
      report('live at ${state.position}, but $delivered arrived');
    }
    if (stats.maxWaitingEvents > 13) report('${stats.maxWaitingEvents} waited');
  }

  // From now on the network and the database work.
  for (var i = 0; i < 400 && problem == null; i++) {
    if (!ready.contains(source.last) && source.last.isOpen) {
      confirm(source.last);
    }
    while (onTheWay.isNotEmpty) {
      final (from, position) = onTheWay.removeAt(0);
      deliver(from, position);
    }
    await answer(well: true);
    source.last.send(LiveHeartbeat(position: server.head));
    await h.advance(const Duration(milliseconds: 500));
    final state = h.hub.peek(view);
    if (state.status == LiveStatus.live && i > 3) break;
  }
  final end = h.hub.peek(view);
  if (end.status != LiveStatus.live ||
      end.position != server.head ||
      !same(end.valueOrNull!, server.at(server.head))) {
    report('ended with $end ${end.valueOrNull}, server at ${server.head}');
  }
  await h.client.close();
  return problem == null ? null : '$problem\n${log.join('\n')}';
}

void main() {
  for (final delivery in LiveDelivery.values) {
    // A failure prints its seed and every step before it.
    test(
      'a bad network never leads to a wrong value, ${delivery.name}',
      () async {
        for (var seed = 0; seed < 400; seed++) {
          final problem = await _run(seed, delivery);
          if (problem != null) fail(problem);
        }
      },
    );
  }
}
