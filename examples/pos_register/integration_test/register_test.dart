import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/scenario.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final name = 'test_${DateTime.now().microsecondsSinceEpoch}';

  testWidgets(
    'sells without a connection, and each sale arrives once',
    (tester) =>
        runScenario(tester, (till) => driftDatabase(name: '${name}_$till')),
  );
}
