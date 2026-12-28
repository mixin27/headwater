import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../src/boundaries.dart';
import '../src/public_text.dart';

void main() {
  late Directory root;

  void write(String path, String text) => File(p.join(root.path, path))
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  setUp(() => root = Directory.systemTemp.createTempSync('headwater_check'));
  tearDown(() => root.deleteSync(recursive: true));

  test('finds planning text in every public place', () {
    write('README.md', 'Offline support arrives in M6.');
    write('packages/a/CHANGELOG.md', 'See the roadmap.');
    write('packages/a/pubspec.yaml', 'name: a\ndescription: Coming soon.');
    write('packages/a/lib/a.dart', '/// Covers T04.\nclass A {}');
    write('packages/a/example/a.dart', '// planned');
    write('examples/b/bin/b.dart', '// see docs/adr/0001');
    write('site/src/content/docs/a.mdx', 'Not implemented');
    write('protocol/v1/GUIDE.md', 'TODO');
    expect(checkPublicText(root), hasLength(8));
  });

  test('ignores planning docs and ordinary text', () {
    write('docs/roadmap.md', 'M6 milestone');
    write('README.md', 'Uses MP3, HTTP2, and 10M rows. The next page loads.');
    write('packages/a/lib/a.dart', 'class A<T> {}');
    expect(checkPublicText(root), isEmpty);
  });

  test('finds forbidden dependencies and imports', () {
    write('packages/headwater_core/pubspec.yaml', '''
name: headwater_core
dependencies:
  flutter: {sdk: flutter}
  headwater: any
''');
    write('packages/headwater_core/lib/a.dart', '''
import 'dart:io';
import 'package:headwater/src/client.dart';
import 'package:other/other.dart';
''');
    write('packages/mystery/pubspec.yaml', 'name: mystery');
    final problems = checkBoundaries(root);
    for (final expected in [
      'must not depend on flutter',
      'must not depend on headwater',
      'imports dart:io',
      'private files of headwater',
      'other, which is not a dependency',
      'mystery is not listed',
    ]) {
      expect(problems, contains(contains(expected)));
    }
    expect(problems, hasLength(6));
  });
}
