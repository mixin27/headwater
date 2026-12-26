import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// Which headwater packages each package may depend on. A new package must be
/// added here.
const allowedDependencies = <String, Set<String>>{
  'headwater_core': {},
  'headwater': {'headwater_core'},
};

/// Packages that may use Flutter.
const flutterPackages = <String>{};

/// SDK libraries that do not exist on every platform.
const _platformLibraries = {
  'dart:io',
  'dart:ffi',
  'dart:isolate',
  'dart:html',
  'dart:js_interop',
  'dart:mirrors',
};

final _directive = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

/// Returns every forbidden dependency or import under `packages/`.
List<String> checkBoundaries(Directory root) {
  final problems = <String>[];
  final packages = Directory(
    p.join(root.path, 'packages'),
  ).listSync().whereType<Directory>();
  for (final package in packages) {
    final name = p.basename(package.path);
    final allowed = allowedDependencies[name];
    if (allowed == null) {
      problems.add('$name is not listed in tool/src/boundaries.dart');
      continue;
    }
    final pubspec =
        loadYaml(File(p.join(package.path, 'pubspec.yaml')).readAsStringSync())
            as YamlMap;
    final declared = {
      ...?(pubspec['dependencies'] as YamlMap?)?.keys.cast<String>(),
    };
    for (final dependency in declared) {
      if (dependency.startsWith('headwater') && !allowed.contains(dependency)) {
        problems.add('$name must not depend on $dependency');
      }
      if (dependency == 'flutter' && !flutterPackages.contains(name)) {
        problems.add('$name must not depend on flutter');
      }
    }
    final files = Directory(p.join(package.path, 'lib'))
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));
    for (final file in files) {
      final where = p.relative(file.path, from: root.path);
      for (final match in _directive.allMatches(file.readAsStringSync())) {
        final uri = match.group(1)!;
        if (_platformLibraries.contains(uri)) {
          problems.add('$where imports $uri');
        }
        if (!uri.startsWith('package:')) continue;
        final target = uri.substring('package:'.length).split('/').first;
        if (target == name) continue;
        if (!declared.contains(target)) {
          problems.add('$where imports $target, which is not a dependency');
        }
        if (uri.startsWith('package:$target/src/')) {
          problems.add('$where imports private files of $target');
        }
      }
    }
  }
  return problems;
}
