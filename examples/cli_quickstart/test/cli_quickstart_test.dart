import 'package:cli_quickstart/cli_quickstart.dart';
import 'package:test/test.dart';

void main() {
  test('shows each step', () async {
    final lines = <String>[];
    await runDemo(lines.add);
    expect(lines, [
      'Shared: 3 readers, 1 request',
      'Cached: still 1 request',
      'Retried: 2 tries for one refresh',
      'Cancelled: CancelledFailure: The read was cancelled.',
      'Sold 2: 8 left',
      'Refreshed: 10, then 8',
      'Offline: There is no connection.',
      'Still showing: 8',
    ]);
  });
}
