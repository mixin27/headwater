import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// Tries what publishing would do, without publishing anything.
///
/// It copies the last commit, allows publishing in the copy, and prints the
/// result of a dry run for each package, in the order to publish them.
Future<void> main() async {
  final root = p.dirname(p.dirname(p.fromUri(Platform.script)));
  final work = Directory.systemTemp.createTempSync('headwater_release');
  try {
    final archive = p.join(work.path, 'repository.tar');
    await _run('git', ['archive', '--output', archive, 'HEAD'], root);
    final copy = Directory(p.join(work.path, 'headwater'))..createSync();
    await _run('tar', ['-xf', archive, '-C', copy.path], root);

    // The compiled extension is not in git.
    const built = 'packages/headwater_devtools/extension/devtools/build';
    if (!Directory(p.join(root, built)).existsSync()) {
      stderr.writeln('Build the DevTools extension first. See releasing.md.');
      exitCode = 1;
      return;
    }
    _copy(Directory(p.join(root, built)), p.join(copy.path, built));

    final needs = <String, Set<String>>{};
    for (final package in Directory(p.join(copy.path, 'packages')).listSync()) {
      final file = File(p.join(package.path, 'pubspec.yaml'));
      final text = file.readAsStringSync();
      final yaml = loadYaml(text) as YamlMap;
      needs[p.basename(package.path)] = {
        for (final name in (yaml['dependencies'] as YamlMap? ?? {}).keys)
          if ('$name'.startsWith('headwater')) '$name',
      };
      file.writeAsStringSync(text.replaceFirst('publish_to: none\n', ''));
    }
    await _run(Platform.resolvedExecutable, ['pub', 'get'], copy.path);

    final done = <String>{};
    while (done.length < needs.length) {
      final name = (needs.keys.toList()..sort()).firstWhere(
        (name) => !done.contains(name) && done.containsAll(needs[name]!),
      );
      done.add(name);
      final result = await Process.run(Platform.resolvedExecutable, [
        'pub',
        'publish',
        '--dry-run',
      ], workingDirectory: p.join(copy.path, 'packages', name));
      final output = '${result.stdout}${result.stderr}';
      final size = RegExp(
        'Total compressed archive size: .*',
      ).stringMatch(output);
      final isGood = result.exitCode == 0 && output.contains(' 0 warnings');
      stdout.writeln(
        '${isGood ? 'ok  ' : 'FAIL'} ${done.length}. $name. $size',
      );
      if (!isGood) {
        stdout.writeln(output);
        exitCode = 1;
      }
    }
  } finally {
    work.deleteSync(recursive: true);
  }
}

Future<void> _run(String command, List<String> arguments, String at) async {
  final result = await Process.run(command, arguments, workingDirectory: at);
  if (result.exitCode != 0) {
    throw ProcessException(command, arguments, '${result.stderr}');
  }
}

void _copy(Directory from, String to) {
  for (final entity in from.listSync(recursive: true)) {
    if (entity is! File) continue;
    final target = p.join(to, p.relative(entity.path, from: from.path));
    Directory(p.dirname(target)).createSync(recursive: true);
    entity.copySync(target);
  }
}
