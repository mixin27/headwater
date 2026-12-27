import 'dart:io';

import 'package:benchmarks/records.dart';

Future<void> main() async {
  final report = await measureRecords(count: 100000);
  report.lines.forEach(stdout.writeln);
  if (report.failures.isNotEmpty) exitCode = 1;
}
