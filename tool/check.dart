import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'src/boundaries.dart';
import 'src/public_text.dart';

/// The outcome of one step: `null` when it passed, else what went wrong.
typedef Step = Future<String?> Function();

final root = Directory(p.dirname(p.dirname(p.fromUri(Platform.script))));
final dart = Platform.resolvedExecutable;

final suites = <String, Map<String, Step>>{
  'format': {
    'format': () =>
        run(['format', '--output=none', '--set-exit-if-changed', '.']),
  },
  'analyze': {
    'analyze': () => run(['analyze', '--fatal-infos']),
  },
  'boundaries': {'boundaries': () async => list(checkBoundaries(root))},
  'public-text': {'public text': () async => list(checkPublicText(root))},
  'unit': {
    for (final dir in testDirectories())
      'unit ${p.basename(dir)}': () => run(['test'], dir),
    'unit tool': () => run(['test', 'tool/test']),
  },
  'web': {
    for (final dir in testDirectories().where((d) => d.contains('packages')))
      'web ${p.basename(dir)}': () => run(['test', '-p', 'node'], dir),
  },
  'consumer': {'consumer': consumer},
};

Future<void> main(List<String> arguments) async {
  final chosen = <String>[];
  for (var i = 0; i < arguments.length; i++) {
    if (arguments[i] == '--suite' && i + 1 < arguments.length) {
      chosen.add(arguments[++i]);
    } else {
      final help = arguments[i] == '--help';
      (help ? stdout : stderr).writeln(
        'Usage: dart run tool/check.dart [--suite <name>]...\n'
        'Suites: ${suites.keys.join(', ')}. The default is all of them.',
      );
      exit(help ? 0 : 64);
    }
  }
  final unknown = chosen.where((name) => !suites.containsKey(name));
  if (unknown.isNotEmpty) {
    stderr.writeln('Unknown suite: ${unknown.join(', ')}');
    exit(64);
  }

  final waiting = [
    for (final name in chosen.isEmpty ? suites.keys : chosen)
      ...suites[name]!.entries,
  ];
  var failed = 0;
  Future<void> worker() async {
    while (waiting.isNotEmpty) {
      final MapEntry(key: name, value: step) = waiting.removeAt(0);
      final watch = Stopwatch()..start();
      String? problem;
      try {
        problem = await step();
      } on Object catch (error) {
        problem = 'Could not run: $error';
      }
      if (problem != null) failed++;
      final seconds = (watch.elapsedMilliseconds / 1000).toStringAsFixed(1);
      stdout.writeln(
        '${problem == null ? 'ok  ' : 'FAIL'} $name (${seconds}s)',
      );
      if (problem != null) stdout.writeln(problem);
    }
  }

  // A few steps at a time, to leave the machine usable.
  final workers = (Platform.numberOfProcessors ~/ 2).clamp(1, 4);
  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  stdout.writeln(failed == 0 ? 'All checks passed.' : '$failed failed.');
  exitCode = failed == 0 ? 0 : 1;
}

/// Packages and examples that have tests.
List<String> testDirectories() => [
  for (final group in ['packages', 'examples'])
    for (final dir
        in Directory(p.join(root.path, group))
            .listSync()
            .whereType<Directory>()
            .where((d) => Directory(p.join(d.path, 'test')).existsSync()))
      dir.path,
]..sort();

String? list(List<String> problems) =>
    problems.isEmpty ? null : problems.map((x) => '  $x').join('\n');

Future<String?> run(List<String> arguments, [String? directory]) async {
  final result = await Process.run(
    dart,
    arguments,
    workingDirectory: directory ?? root.path,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return result.exitCode == 0 ? null : '${result.stdout}${result.stderr}';
}

/// Uses the packages from a project outside the workspace, without Flutter,
/// with the lowest and the newest dependency versions.
Future<String?> consumer() async {
  final work = Directory.systemTemp.createTempSync('headwater_consumer');
  try {
    String package(String name) =>
        jsonEncode({'path': p.join(root.path, 'packages', name)});
    File(p.join(work.path, 'pubspec.yaml')).writeAsStringSync('''
name: consumer
publish_to: none
environment:
  sdk: ^3.10.0
dependencies:
  dio: ^5.9.0
  headwater: ${package('headwater')}
  headwater_dio: ${package('headwater_dio')}
dependency_overrides:
  headwater_core: ${package('headwater_core')}
''');
    final main = File(p.join(work.path, 'bin', 'main.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('''
import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_dio/headwater_dio.dart';

Future<void> main() async {
  final client = DataClient();
  var calls = 0;
  final query = DataQuery<int>(
    key: QueryKey(['answer']),
    fetcher: (_) async => ++calls,
  );
  final values = await Future.wait([client.fetch(query), client.fetch(query)]);
  final dio = Dio();
  final unreachable = DataQuery<int>.withInfo(
    key: QueryKey(['unreachable']),
    policy: const QueryPolicy(retry: RetryPolicy.none()),
    fetcher: (context) => dio.fetchQuery(
      context,
      'http://127.0.0.1:1/',
      decode: (_) => 1,
    ),
  );
  var problem = '';
  try {
    await client.fetch(unreachable);
  } on TransportFailure catch (failure) {
    problem = failure.problem.name;
  }
  dio.close();
  await client.close();
  print('\$values \$calls \$problem');
}
''');
    // Test tooling raises versions inside the workspace, so the lowest versions
    // the packages allow can only be tested here.
    for (final resolve in ['downgrade', 'upgrade']) {
      final resolved = await run(['pub', resolve], work.path);
      if (resolved != null) return resolved;
      final lock = File(p.join(work.path, 'pubspec.lock')).readAsStringSync();
      if (lock.contains('flutter')) return 'Flutter packages were resolved.';
      if (resolve == 'downgrade') {
        for (final name in ['meta', 'dio']) {
          final version = RegExp('  $name:[\\s\\S]*?version: "([^"]+)"');
          final found = version.firstMatch(lock)?.group(1);
          stdout.writeln('     lowest $name: $found');
        }
      }

      final result = await Process.run(dart, [
        'run',
        main.path,
      ], workingDirectory: work.path);
      if ('${result.stdout}'.trim() != '[1, 1] 1 offline') {
        return 'Unexpected output after pub $resolve: '
            '${result.stdout}${result.stderr}';
      }
    }
    return await run(['compile', 'js', '-o', 'out.js', main.path], work.path);
  } finally {
    work.deleteSync(recursive: true);
  }
}
