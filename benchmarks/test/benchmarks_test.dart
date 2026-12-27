@TestOn('vm')
library;

import 'package:benchmarks/pages.dart';
import 'package:benchmarks/records.dart';
import 'package:test/test.dart';

void main() {
  test('paging stays within its limits', () async {
    final report = await measurePages(count: 5000, pages: 30);
    expect(report.failures, isEmpty, reason: report.lines.join('\n'));
  });

  test('changing one record stays within its limits', () async {
    final report = await measureRecords(count: 5000, changes: 200);
    expect(report.failures, isEmpty, reason: report.lines.join('\n'));
  });
}
