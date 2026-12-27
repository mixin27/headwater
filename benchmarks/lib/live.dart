import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:headwater/headwater.dart';
import 'package:headwater_core/testing.dart';
import 'package:headwater_realtime/headwater_realtime.dart';

import 'report.dart';

const _stocks = 1000;

/// A server that sends numbered JSON messages, of which some get lost.
class _Server {
  _Server(this.clock, {required this.loss});

  final Clock clock;
  final double loss;
  final Random _random = Random(1);
  final StreamController<Object?> _messages = StreamController(sync: true);
  final List<int> _prices = List.filled(_stocks, 1000);

  /// The sum of the first n trades.
  final List<int> sums = [0];
  int lost = 0;

  Map<String, int> get prices => {
    for (final (i, price) in _prices.indexed) 'S$i': price,
  };

  Future<LiveChannel> connect(DataScope scope) async => LiveChannel(
    messages: _messages.stream,
    send: (message) {
      final topic = (message! as String).split(' ').last;
      _messages.add(jsonEncode({'topic': topic, 'ready': sums.length - 1}));
    },
    close: () {},
  );

  /// Answers after 100 ms, with what is there after half of that.
  Future<LiveSnapshot<T>> load<T>(T Function() read) {
    final result = Completer<LiveSnapshot<T>>();
    clock.schedule(const Duration(milliseconds: 50), () {
      final snapshot = LiveSnapshot(read(), through: sums.length - 1);
      clock.schedule(
        const Duration(milliseconds: 50),
        () => result.complete(snapshot),
      );
    });
    return result.future;
  }

  void trade() {
    final stock = _random.nextInt(_stocks);
    final price = _prices[stock] += _random.nextInt(21) - 10;
    final amount = 1 + _random.nextInt(100);
    sums.add(sums.last + amount);
    final number = sums.length - 1;
    for (final (topic, value) in [('prices', price), ('trades', amount)]) {
      if (_random.nextDouble() < loss) {
        lost++;
        continue;
      }
      _messages.add(
        jsonEncode({
          'topic': topic,
          'id': 'S$stock',
          'number': number,
          'value': value,
        }),
      );
    }
  }
}

/// Two topics that follow a [_Server].
class _Follower {
  _Follower(this.server, this.clock) {
    client = DataClient(
      config: ClientConfig(clock: clock, random: Random(1)),
    );
    hub = LiveHub(client);
    final socket = LiveSocket(
      connect: server.connect,
      subscribe: (topic, after) => 'join $topic',
      unsubscribe: (topic) => 'leave $topic',
      read: _read,
      clock: clock,
    );
    prices = LiveView(
      key: QueryKey(const ['prices']),
      source: socket.topic('prices', decode: (data) => data! as int),
      delivery: LiveDelivery.latest,
      load: (_) => server.load(() => server.prices),
      apply: (prices, events) => {
        ...prices,
        for (final event in events) event.id! as String: event.data,
      },
    );
    volume = LiveView(
      key: QueryKey(const ['volume']),
      source: socket.topic('trades', decode: (data) => data! as int),
      delivery: LiveDelivery.every,
      load: (_) => server.load(() => server.sums.last),
      apply: (volume, events) =>
          events.fold(volume, (sum, event) => sum + event.data),
    );
    hub.watch(prices).listen((_) {});
    hub.watch(volume).listen((state) {
      final value = state.valueOrNull;
      if (value == null) return;
      states++;
      if (value != server.sums[state.position!]) wrong++;
      final now = clock.elapsed();
      if (!state.isCurrent) {
        _brokenSince ??= now;
      } else if (_brokenSince case final since?) {
        recoveries.add((now - since).inMicroseconds);
        _brokenSince = null;
      }
    });
  }

  final _Server server;
  final Clock clock;
  late final DataClient client;
  late final LiveHub hub;
  late final LiveView<Map<String, int>, int> prices;
  late final LiveView<int, int> volume;

  int states = 0;
  int wrong = 0;
  final List<int> recoveries = [];
  Duration? _brokenSince;

  static LiveFrame _read(Object? message) {
    final text = message! as String;
    final json = jsonDecode(text) as Map<String, Object?>;
    final topic = json['topic']! as String;
    final ready = json['ready'] as int?;
    return LiveFrame(
      topic,
      ready != null
          ? LiveReady(position: ready)
          : LiveEvent(
              json['value'],
              id: json['id'],
              position: json['number']! as int,
              size: text.length * 2,
            ),
    );
  }

  bool get isLive =>
      hub.peek(prices).status == LiveStatus.live &&
      hub.peek(volume).status == LiveStatus.live;

  void checkEnd(Report report) {
    final last = server.sums.length - 1;
    final price = hub.peek(prices), sum = hub.peek(volume);
    final expected = server.prices;
    report
      ..check(
        'every price is right in the end',
        price.position == last &&
            price.valueOrNull!.length == _stocks &&
            expected.keys.every((id) => price.valueOrNull![id] == expected[id]),
      )
      ..check(
        'the volume is right in the end',
        sum.position == last && sum.valueOrNull == server.sums.last,
      )
      ..check(
        'the volume was right at every moment ($states states)',
        wrong == 0,
      );
    final stats = hub.stats;
    final most = max(
      stats[prices.key]!.maxWaitingEvents,
      stats[volume.key]!.maxWaitingEvents,
    );
    report.check('at most 4,097 events waited per topic ($most)', most <= 4097);
  }
}

/// 1,000 trades a second for [minutes], then 10,000 a second for
/// [burstSeconds]. Time is simulated, so this takes as long as the work does.
/// Each trade is two events.
Future<Report> measureMarket({int minutes = 10, int burstSeconds = 10}) async {
  final clock = FakeClock();
  final server = _Server(clock, loss: 0.0005);
  final follower = _Follower(server, clock);
  final report = Report();

  Future<void> pass() async {
    clock.advance(const Duration(milliseconds: 10));
    // Everything that is queued runs before more time passes.
    await Future<void>(() {});
  }

  Future<void> run(String name, int seconds, int perSecond) async {
    final watch = Stopwatch()..start();
    for (var step = 0; step < seconds * 100; step++) {
      for (var i = 0; i < perSecond ~/ 100; i++) {
        server.trade();
      }
      await pass();
    }
    watch.stop();
    final events = seconds * perSecond * 2;
    report
      ..add(
        name,
        '$events events in ${watch.elapsedMilliseconds} ms of work, '
        '${(watch.elapsedMicroseconds / events).toStringAsFixed(2)} µs each',
      )
      ..add(
        '  share of one processor core',
        '${(watch.elapsedMicroseconds / seconds / 10000).toStringAsFixed(1)}%',
      );
  }

  for (var i = 0; i < 100; i++) {
    await pass();
  }
  await run('$minutes min at 1,000 trades/s', minutes * 60, 1000);
  await run('$burstSeconds s at 10,000 trades/s', burstSeconds, 10000);
  for (var i = 0; i < 6000 && !follower.isLive; i++) {
    server.trade();
    await pass();
  }
  for (var i = 0; i < 20; i++) {
    await pass();
  }
  final gaps = follower.hub.stats[follower.volume.key]!.gaps;
  report
    ..add('messages lost', server.lost)
    ..add('gaps noticed in the volume', gaps)
    ..time('volume out of date, simulated', follower.recoveries);
  follower.checkEnd(report);
  await follower.client.close();
  return report;
}

/// The burst in real time, to see how long events wait.
Future<Report> measureDelay({int seconds = 10}) async {
  final clock = SystemClock();
  final server = _Server(clock, loss: 0);
  final follower = _Follower(server, clock);
  final report = Report();
  while (!follower.isLive) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  final watch = Stopwatch()..start();
  var sent = 0;
  while (watch.elapsed < Duration(seconds: seconds)) {
    while (sent < watch.elapsedMilliseconds * 10) {
      server.trade();
      sent++;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  await Future<void>.delayed(const Duration(milliseconds: 300));
  final delay = follower.hub.stats[follower.volume.key]!.maxDelay;
  report
    ..add('trades in $seconds s of real time', sent)
    ..add(
      'longest wait until applied, with updates every 100 ms',
      '${delay.inMilliseconds} ms',
    );
  follower.checkEnd(report);
  await follower.client.close();
  return report;
}
