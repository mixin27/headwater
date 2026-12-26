import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/scenario.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final name = 'test_${DateTime.now().microsecondsSinceEpoch}';

  testWidgets(
    'shows saved products after a restart without a connection',
    (tester) => runScenario(tester, () => driftDatabase(name: name)),
  );
}
