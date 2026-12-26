import 'dart:async';

import 'package:headwater/headwater.dart';
import 'package:headwater_core/testing.dart';
import 'package:test/test.dart';

/// Lets every queued microtask and stream event run.
Future<void> settle() => pumpEventQueue();

/// One call to a fetcher, finished by the test.
class Call<T> {
  Call(this.context);
  final QueryContext context;
  final Completer<T> completer = Completer<T>();

  bool get cancelled => context.cancelSignal.isCancelled;
}

/// Records fetcher calls and leaves them open.
class FakeSource<T> {
  final List<Call<T>> calls = [];

  Future<T> fetch(QueryContext context) {
    final call = Call<T>(context);
    calls.add(call);
    return call.completer.future;
  }

  Future<void> succeed(int index, T value) {
    calls[index].completer.complete(value);
    return settle();
  }

  Future<void> fail(int index, [Object error = 'offline']) {
    calls[index].completer.completeError(error);
    return settle();
  }
}

class RecordingObserver implements DataObserver {
  final List<DataEvent> events = [];
  Iterable<DataEventKind> get kinds => events.map((e) => e.kind);

  @override
  void onEvent(DataEvent event) => events.add(event);
}

const alice = DataScope(tenant: 't', principal: 'alice');
const bob = DataScope(tenant: 't', principal: 'bob');

/// A client on a fake clock that must end with nothing left running.
class Harness {
  Harness({int maxInactive = 256}) {
    client = DataClient(
      scope: alice,
      config: ClientConfig(
        clock: clock,
        maxInactiveQueries: maxInactive,
        observers: [observer],
      ),
    );
    addTearDown(() async {
      await client.close();
      await settle();
      expect(client.stats.toString(), empty);
      expect(clock.activeTimers, 0, reason: 'timers left after close');
    });
  }

  static const empty =
      'ClientStats(queries: 0, requests: 0, watchers: 0, reads: 0)';

  final FakeClock clock = FakeClock();
  final RecordingObserver observer = RecordingObserver();
  late final DataClient client;
}

DataQuery<T> query<T>(
  FakeSource<T> source, {
  List<Object?> key = const ['item'],
  QueryPolicy? policy,
}) => DataQuery<T>(
  key: QueryKey(key),
  fetcher: source.fetch,
  policy: policy,
  label: 'item',
);
