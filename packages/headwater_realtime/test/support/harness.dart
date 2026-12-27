import 'dart:math';

import 'package:headwater/headwater.dart';
import 'package:headwater_realtime/headwater_realtime.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

export 'package:headwater/headwater.dart';
export 'package:headwater_realtime/headwater_realtime.dart';
export 'package:headwater_testing/headwater_testing.dart';

const alice = DataScope(tenant: 't', principal: 'alice');
const bob = DataScope(tenant: 't', principal: 'bob');
const offline = TransportFailure(TransportProblem.offline);
const tick = Duration(milliseconds: 100);
const gapWait = Duration(milliseconds: 250);

/// A hub on a fake clock that must end with nothing left running.
class Harness {
  Harness({int maxEvents = 32768, int? maxBytes, EntityHost? entities}) {
    client = DataClient(
      scope: alice,
      config: ClientConfig(
        clock: clock,
        random: Random(1),
        observers: [observer],
        entities: entities,
      ),
    );
    hub = LiveHub(client, maxEvents: maxEvents, maxBytes: maxBytes);
    addTearDown(() async {
      await client.close();
      await settle();
      expect(hub.stats, isEmpty);
      expect(hub.waitingEvents, 0);
      expect(clock.activeTimers, 0, reason: 'timers left after close');
      expect(client.stats.requests, 0);
    });
  }

  final FakeClock clock = FakeClock();
  final RecordingObserver observer = RecordingObserver();
  late final DataClient client;
  late final LiveHub hub;

  Future<void> advance(Duration duration) async {
    await settle();
    clock.advance(duration);
    await settle();
  }
}

/// A topic whose value is the list of all events, on top of what loads.
class ListTopic {
  ListTopic(
    this.h, {
    this.delivery = LiveDelivery.every,
    LivePolicy policy = const LivePolicy(),
    bool canResume = false,
    bool canPause = false,
  }) : source = FakeLiveSource(canResume: canResume, canPause: canPause) {
    view = LiveView(
      key: QueryKey(const ['list']),
      source: source,
      delivery: delivery,
      load: loads.fetch,
      apply: (value, events) => [...value, for (final e in events) e.data],
      policy: policy,
      label: 'list',
    );
  }

  final Harness h;
  final LiveDelivery delivery;
  final FakeLiveSource<int> source;
  final FakeSource<LiveSnapshot<List<int>>> loads = FakeSource();
  late final LiveView<List<int>, int> view;
  final List<LiveState<List<int>>> states = [];

  LiveState<List<int>> get state => h.hub.peek(view);
  LiveStats get stats => h.hub.stats[view.key]!;

  Future<void> listen() async {
    h.hub.watch(view).listen(states.add);
    await settle();
  }

  /// Connects, and loads a snapshot that holds 1 to [through].
  Future<void> start(int through) async {
    await listen();
    source.last.ready();
    await settle();
    await load(through);
    await h.advance(Duration.zero);
  }

  /// Answers the newest load with 1 to [through].
  Future<void> load(int through) => loads.succeed(
    loads.calls.length - 1,
    LiveSnapshot(upTo(through), through: through),
  );

  /// Sends events whose data is their position.
  void send(Iterable<int> positions, {int? connection}) {
    final link = connection == null
        ? source.last
        : source.connections[connection];
    for (final position in positions) {
      link.send(LiveEvent(position, position: position));
    }
  }
}

List<int> upTo(int last) => [for (var i = 1; i <= last; i++) i];
