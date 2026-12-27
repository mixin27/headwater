import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// Which headwater packages each package may depend on. A new package must be
/// added here.
const allowedDependencies = <String, Set<String>>{
  'headwater_core': {},
  'headwater': {'headwater_core'},
  'headwater_conformance': {},
  'headwater_devtools': {'headwater'},
  'headwater_dio': {'headwater_core'},
  'headwater_drift': {'headwater_core'},
  'headwater_entities': {'headwater_core'},
  'headwater_flutter': {'headwater', 'headwater_realtime'},
  'headwater_protocol': {
    'headwater',
    'headwater_dio',
    'headwater_realtime',
    'headwater_sync',
  },
  'headwater_realtime': {'headwater'},
  'headwater_server': {},
  'headwater_sync': {'headwater'},
  'headwater_testing': {'headwater_core'},
  'headwater_tracelens': {'headwater_core'},
};

/// Packages that may use Flutter.
const flutterPackages = {'headwater_flutter'};

/// Packages that only run on a server or a computer of a developer.
const vmPackages = {'headwater_conformance', 'headwater_server'};

/// Files that may import `dart:io`, and why.
const _allowedPlatformFiles = {
  // Chosen by a conditional import, so it is never compiled for the web.
  'packages/headwater_dio/lib/src/unsent_io.dart',
  // A command that starts servers and talks to them.
  'packages/headwater_conformance/lib/src/cli.dart',
  'packages/headwater_conformance/lib/src/server.dart',
  // A real local server for adapter tests, which run on the VM.
  'packages/headwater_testing/lib/http_contract.dart',
};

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
        if (_platformLibraries.contains(uri) &&
            !_allowedPlatformFiles.contains(p.posix.joinAll(p.split(where)))) {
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
