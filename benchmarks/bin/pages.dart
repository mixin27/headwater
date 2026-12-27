import 'dart:io';

import 'package:benchmarks/pages.dart';

Future<void> main() async {
  final report = await measurePages(count: 1000000, pages: 400);
  report.lines.forEach(stdout.writeln);
  if (report.failures.isNotEmpty) exitCode = 1;
}
