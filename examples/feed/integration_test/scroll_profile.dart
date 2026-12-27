import 'dart:math';
import 'dart:ui';

import 'package:drift_flutter/drift_flutter.dart';
import 'package:feed/feed_api.dart';
import 'package:feed/main.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

/// Scrolls through many pages that load, are saved and leave memory, and
/// measures frames.
///
/// Only a profile build gives useful numbers.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized()
    ..framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('scrolling stays smooth while pages load', (tester) async {
    final refreshRate = tester.view.display.refreshRate;
    await tester.pumpWidget(
      FeedApp(
        api: FeedApi(delay: const Duration(milliseconds: 50)),
        open: () => driftDatabase(
          name: 'profile_${DateTime.now().microsecondsSinceEpoch}',
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    final list = find.byType(CustomScrollView);
    final position = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)),
        )
        .position;
    Future<void> scroll(double distance) async {
      await tester.fling(list, Offset(0, distance), 4000);
      await tester.pump(const Duration(milliseconds: 600));
    }

    // The first scroll only warms up.
    await scroll(-500);
    await scroll(500);
    final frames = <FrameTiming>[];
    void collect(List<FrameTiming> timings) => frames.addAll(timings);
    SchedulerBinding.instance.addTimingsCallback(collect);
    var farthest = 0.0;
    for (var run = 0; run < 5; run++) {
      for (final distance in [-500.0, 500.0]) {
        for (var i = 0; i < 5; i++) {
          await scroll(distance);
          farthest = max(farthest, position.pixels);
        }
      }
    }
    // Timings arrive up to a second later.
    await tester.pump(const Duration(milliseconds: 1500));
    SchedulerBinding.instance.removeTimingsCallback(collect);
    expect(farthest, greaterThan(5000), reason: 'no new page was needed');
    expect(_share(frames, refreshRate), lessThan(0.01));
    binding.reportData = {
      'refreshRate': refreshRate,
      'scrolled to': farthest.round(),
      ..._describe(frames, refreshRate),
    };
    debugPrint('${binding.reportData}');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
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
