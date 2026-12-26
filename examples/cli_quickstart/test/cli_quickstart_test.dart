import 'package:cli_quickstart/cli_quickstart.dart';
import 'package:test/test.dart';

void main() {
  test('shows a cold load, a warm read and a failed refresh', () async {
    final lines = <String>[];
    await runDemo(lines.add);
    expect(lines, [
      'Cold load: 3 readers, 1 request',
      'Warm read: still 1 request',
      'Refresh failed: The fetcher threw StateError.',
      'Still showing: Coffee, Tea, Juice',
      'Closed: 0 requests running',
    ]);
  });
}
