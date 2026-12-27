import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'scenario.dart';

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('feed'));
  tearDown(() => folder.deleteSync(recursive: true));

  testWidgets(
    'searches, pages, edits and restarts without a connection',
    (tester) => runScenario(
      tester,
      () => NativeDatabase(File('${folder.path}/feed.db')),
    ),
  );
}
