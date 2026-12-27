import 'dart:io';

import 'package:benchmarks/policies.dart';

Future<void> main() async {
  final report = await measurePolicies();
  report.lines.forEach(stdout.writeln);
  if (report.failures.isNotEmpty) exitCode = 1;
}
