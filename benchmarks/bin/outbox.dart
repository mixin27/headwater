import 'dart:io';

import 'package:benchmarks/outbox.dart';

Future<void> main() async {
  final report = await measureOutbox();
  report.lines.forEach(stdout.writeln);
  if (report.failures.isNotEmpty) exitCode = 1;
}
