@TestOn('js')
library;

import 'package:headwater_core/headwater_core.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:test/test.dart';

void main() {
  // Databases in a browser need extra files, so this only proves that the
  // package compiles and loads.
  test('compiles for the web', () {
    expect(DriftCacheStore.new, isA<Function>());
    expect(DriftRecords<int>.new, isA<Function>());
    expect(const DataScope(tenant: 'a').canonical, '["","a","",""]');
  });
}
