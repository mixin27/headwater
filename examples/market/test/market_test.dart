import 'package:flutter_test/flutter_test.dart';

import 'scenario.dart';

void main() {
  testWidgets(
    'prices and volume stay right while messages get lost',
    (tester) async => printOnFailure(await runScenario(tester)),
  );
}
