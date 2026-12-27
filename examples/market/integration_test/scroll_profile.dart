import 'dart:math';
import 'dart:ui';

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:market/main.dart';
import 'package:market/market_server.dart';
import 'package:material_ui/material_ui.dart';

/// Scrolls through the stocks with and without trades, and measures frames.
///
/// Only a profile build gives useful numbers. See the README.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized()
    ..framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('scrolling stays smooth while prices change', (tester) async {
    final results = <String, Object>{
      'refreshRate': tester.view.display.refreshRate,
    };
    for (final rate in [0, 1000]) {
      final server = MarketServer()..rate = rate;
      await tester.pumpWidget(MarketApp(key: ValueKey(rate), server: server));
      await tester.pump(const Duration(seconds: 1));
      final list = find.byType(Scrollable).last;
      // The first scroll only warms up.
      await _scroll(tester, list, 2);
      final position = tester.state<ScrollableState>(list).position;
      var farthest = 0.0;
      void follow() => farthest = max(farthest, position.pixels);
      position.addListener(follow);
      final frames = <FrameTiming>[];
      void collect(List<FrameTiming> timings) => frames.addAll(timings);
      SchedulerBinding.instance.addTimingsCallback(collect);
      for (var run = 0; run < 5; run++) {
        await _scroll(tester, list, 2);
      }
      // Timings arrive up to a second later.
      await tester.pump(const Duration(milliseconds: 1500));
      SchedulerBinding.instance.removeTimingsCallback(collect);
      position.removeListener(follow);
      expect(farthest, greaterThan(500), reason: 'the list did not move');
      final result = _describe(frames, tester.view.display.refreshRate);
      expect(_share(frames, tester.view.display.refreshRate), lessThan(0.01));
      results['$rate trades a second'] = {
        ...result,
        'scrolled to': farthest.round(),
      };
    }
    await tester.pumpWidget(const SizedBox());
    binding.reportData = results;
    debugPrint('$results');
  });
}

Future<void> _scroll(WidgetTester tester, Finder list, int times) async {
  for (var i = 0; i < times; i++) {
    for (final distance in [-3000.0, 3000.0]) {
      await tester.fling(list, Offset(0, distance / 6), 3000);
      await tester.pump(const Duration(milliseconds: 700));
    }
  }
}

/// How long a frame may take.
Duration _budget(double refreshRate) =>
    Duration(microseconds: (1000000 / max(refreshRate, 60)).round());

/// The share of frames that took too long. Building and drawing happen on two
/// threads, so each has the whole time.
double _share(List<FrameTiming> frames, double refreshRate) {
  final budget = _budget(refreshRate);
  final late = frames.where(
    (frame) => frame.buildDuration > budget || frame.rasterDuration > budget,
  );
  return late.length / frames.length;
}

Map<String, Object> _describe(List<FrameTiming> frames, double refreshRate) {
  String at(Duration Function(FrameTiming frame) read, double part) {
    final sorted = [for (final frame in frames) read(frame).inMicroseconds]
      ..sort();
    final value = sorted[((sorted.length - 1) * part).round()];
    return '${(value / 1000).toStringAsFixed(2)} ms';
  }

  return {
    'frames': frames.length,
    'allowed': '${_budget(refreshRate).inMicroseconds / 1000} ms',
    'too long': '${(_share(frames, refreshRate) * 100).toStringAsFixed(2)}%',
    for (final (name, part) in [('median', 0.5), ('p95', 0.95), ('p99', 0.99)])
      name:
          'build ${at((frame) => frame.buildDuration, part)}, '
          'draw ${at((frame) => frame.rasterDuration, part)}',
  };
}
