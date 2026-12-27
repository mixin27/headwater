import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'scenario.dart';

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('pos_register'));
  tearDown(() => folder.deleteSync(recursive: true));

  testWidgets(
    'sells without a connection, and each sale arrives once',
    (tester) => runScenario(
      tester,
      (till) => NativeDatabase(File('${folder.path}/till_$till.db')),
    ),
  );
}
