import 'package:headwater_core/headwater_core.dart';
import 'package:headwater_testing/headwater_testing.dart';

Future<void> main() async {
  final source = FakeSource<String>();
  final cancel = CancelController();

  // A client normally makes this call.
  final result = source.fetch(
    QueryContext(scope: const DataScope(), cancelSignal: cancel.signal),
  );
  print('Open calls: ${source.openCalls}');

  await source.succeed(0, 'loaded');
  print('Result: ${await result}');
}
