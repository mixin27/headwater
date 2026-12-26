import 'dart:io';

import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:offline_catalog/database.dart';

import 'scenario.dart';

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('offline_catalog'));
  tearDown(() => folder.deleteSync(recursive: true));

  NativeDatabase open() => NativeDatabase(File('${folder.path}/app.db'));

  testWidgets(
    'shows saved products after a restart without a connection',
    (tester) => runScenario(tester, open),
  );

  test("headwater's tables do not disturb the app's schema", () async {
    final database = AppDatabase(open());
    await DriftCacheStore(database).clear(const DataScope());
    await database.validateDatabaseSchema();
    await database.close();
  });
}
