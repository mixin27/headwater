import 'dart:math';

import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  // The topic decides from ranges which events follow without a gap. Compare
  // that with trying every order by hand.
  test('combined events in any order are applied once and in order', () async {
    for (var seed = 0; seed < 300; seed++) {
      final random = Random(seed);
      final h = Harness();
      final t = ListTopic(
        h,
        policy: const LivePolicy(gapWait: Duration(hours: 1)),
      );
      await t.start(0);
      // Cuts 1 to 30 into events of one to four, and sends them mixed up, some
      // of them twice.
      final events = <LiveEvent<int>>[];
      for (var first = 1; first <= 30;) {
        final last = min(30, first + random.nextInt(4));
        events.add(LiveEvent(last, first: first, position: last));
        first = last + 1;
      }
      final sent = [
        ...events,
        for (final event in events)
          if (random.nextInt(3) == 0) event,
      ]..shuffle(random);
      final received = <LiveEvent<int>>{};
      for (final event in sent) {
        t.source.last.send(event);
        received.add(event);
        await h.advance(tick);
        final expected = events.takeWhile(received.contains);
        expect(t.state.valueOrNull, [
          for (final event in expected) event.data,
        ], reason: 'seed $seed');
        final isComplete = received.length == expected.length;
        expect(
          t.state.status,
          isComplete ? LiveStatus.live : LiveStatus.recovering,
          reason: 'seed $seed',
        );
      }
      expect(t.state.position, 30);
      await h.client.close();
    }
  });
}
