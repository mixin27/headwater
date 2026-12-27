@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('a release build records nothing and answers nobody', () async {
    final folder = Directory.systemTemp.createTempSync('headwater_release');
    addTearDown(() => folder.deleteSync(recursive: true));
    final program = '${folder.path}/release.exe';
    final compiled = await Process.run(Platform.resolvedExecutable, [
      'compile',
      'exe',
      'test/support/release.dart',
      '-o',
      program,
    ]);
    expect(
      compiled.exitCode,
      0,
      reason: '${compiled.stdout}${compiled.stderr}',
    );
    final result = await Process.run(program, const []);
    expect('${result.stdout}'.trim(), 'null 1');
    // The compiler removed the code that would answer.
    final bytes = File(program).readAsBytesSync();
    expect(latin1.decode(bytes), isNot(contains('ext.headwater')));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
