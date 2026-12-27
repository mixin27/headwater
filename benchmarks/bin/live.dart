import 'dart:io';

import 'package:benchmarks/live.dart';

Future<void> main() async {
  for (final measure in [measureMarket, measureDelay]) {
    final report = await measure();
    report.lines.forEach(stdout.writeln);
    stdout.writeln();
    if (report.failures.isNotEmpty) exitCode = 1;
  }
}
