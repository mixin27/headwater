@TestOn('vm')
library;

import 'package:benchmarks/live.dart';
import 'package:benchmarks/outbox.dart';
import 'package:benchmarks/pages.dart';
import 'package:benchmarks/policies.dart';
import 'package:benchmarks/reads.dart';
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

  test('a live market with lost messages stays right', () async {
    final report = await measureMarket(minutes: 1, burstSeconds: 2);
    expect(report.failures, isEmpty, reason: report.lines.join('\n'));
  });

  test('sending a full outbox loses and repeats nothing', () async {
    final report = await measureOutbox(edits: 1000, shelves: 20, restarts: 3);
    expect(report.failures, isEmpty, reason: report.lines.join('\n'));
    // Each edit waits for the disk, which can be slow.
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('reads without a request stay quick', () async {
    final report = await measureReads(entries: 200, reads: 1000, runs: 1);
    expect(report.failures, isEmpty, reason: report.lines.join('\n'));
  });

  test('optional policies help where they should', () async {
    final report = await measurePolicies(reads: 20000, requests: 100);
    expect(report.failures, isEmpty, reason: report.lines.join('\n'));
    // It counts requests and measures no time, so a slow computer may take long.
  }, timeout: const Timeout(Duration(minutes: 3)));
}
