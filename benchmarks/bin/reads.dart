import 'dart:io';

import 'package:benchmarks/reads.dart';

Future<void> main() async {
  final report = await measureReads();
  report.lines.forEach(stdout.writeln);
  if (report.failures.isNotEmpty) exitCode = 1;
}
