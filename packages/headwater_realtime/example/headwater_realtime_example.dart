import 'dart:async';

import 'package:headwater/headwater.dart';
import 'package:headwater_realtime/headwater_realtime.dart';

/// A made-up server that counts visitors. It loses the third message.
class VisitorServer {
  int count = 0;

  Stream<LiveSignal<int>> open(LiveRequest request) async* {
    yield const LiveReady();
    while (count < 5) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      count++;
      if (count != 3) yield LiveEvent(1, position: count);
    }
    // Keeps the connection open.
    await Completer<void>().future;
  }
}

Future<void> main() async {
  final server = VisitorServer();
  final client = DataClient();
  final live = LiveHub(client);

  final visitors = LiveView<int, int>(
    key: QueryKey(['visitors']),
    source: LiveSource.from(server.open),
    delivery: LiveDelivery.every,
    load: (context) => LiveSnapshot(server.count, through: server.count),
    apply: (count, events) =>
        events.fold(count, (sum, event) => sum + event.data),
  );

  await for (final state in live.watch(visitors)) {
    print('${state.valueOrNull} visitors, ${state.status.name}');
    if (state.valueOrNull == 5 && state.isCurrent) break;
  }
  print('${live.stats[visitors.key]!.gaps} gap, and nothing is wrong');
  await client.close();
}
