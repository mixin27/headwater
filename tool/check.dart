import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'src/boundaries.dart';
import 'src/public_text.dart';

/// The outcome of one step: `null` when it passed, else what went wrong.
typedef Step = Future<String?> Function();

final root = Directory(p.dirname(p.dirname(p.fromUri(Platform.script))));
final dart = Platform.resolvedExecutable;

/// The Flutter command that this Dart SDK belongs to.
final flutter = () {
  final name = Platform.isWindows ? 'flutter.bat' : 'flutter';
  final bin = p.join(p.dirname(dart), '..', '..', '..');
  final own = p.normalize(p.join(bin, name));
  return File(own).existsSync() ? own : name;
}();

/// Apps with their own dependencies, outside the workspace.
const apps = [
  'devtools_extension',
  'examples/feed',
  'examples/market',
  'examples/offline_catalog',
  'examples/pos_register',
];

final suites = <String, Map<String, Step>>{
  'format': {
    'format': () =>
        run(['format', '--output=none', '--set-exit-if-changed', '.']),
  },
  'analyze': {
    'analyze': () => run([
      'analyze',
      '--fatal-infos',
      'packages',
      'tool',
      'benchmarks',
      'examples/cli_quickstart',
      'site/snippets',
    ]),
  },
  'boundaries': {'boundaries': () async => list(checkBoundaries(root))},
  'public-text': {'public text': () async => list(checkPublicText(root))},
  'api': {
    'api': () => run(['run', 'tool/api.dart', '--check']),
  },
  'unit': {
    for (final dir in testDirectories())
      'unit ${p.basename(dir)}': () =>
          usesFlutter(dir) ? run(['test'], dir, flutter) : run(['test'], dir),
    'unit tool': () => run(['test', 'tool/test']),
    'unit site/snippets': () =>
        run(['test'], p.join(_site, 'snippets'), flutter),
  },
  'web': {
    for (final dir in webDirectories())
      'web ${p.basename(dir)}': () => run(['test', '-p', 'node'], dir),
  },
  // Needs Chrome, so it only runs if you ask for it.
  'browser': {
    for (final dir in webDirectories())
      'browser ${p.basename(dir)}': () => run(['test', '-p', 'chrome'], dir),
  },
  'consumer': {'consumer': consumer},
  'protocol': {
    'protocol types': () => npm(['run', 'typecheck']),
    'protocol server': () => npm(['test']),
    'protocol client': () => run([
      'test',
      '--run-skipped',
      '--tags',
      'servers',
    ], p.join(root.path, 'packages', 'headwater_protocol')),
    'protocol shared database': () => run([
      'test',
      '--run-skipped',
      '--tags',
      'node',
    ], p.join(root.path, 'packages', 'headwater_server')),
    'protocol conformance Node.js': () => conformance((_) => 'node', [
      p.join(_server, 'test', 'support', 'shop_server.ts'),
    ]),
    'protocol conformance Dart': () => conformance((work) async {
      final program = p.join(work, 'shop_server.exe');
      final package = p.join(root.path, 'packages', 'headwater_server');
      final source = p.join(package, 'test', 'support', 'shop_server.dart');
      final problem = await run([
        'compile',
        'exe',
        source,
        '--output',
        program,
      ]);
      return problem == null ? program : throw StateError(problem);
    }, const []),
    'protocol package': serverPackage,
  },
  // Installs a few hundred npm packages, so it only runs if you ask for it.
  'site': {'site': checkSite},
  'apps': {
    for (final app in apps) 'app ${p.basename(app)}': () => checkApp(app),
  },
};

/// Suites that need more than the SDKs, so they are not in the default.
const onRequest = {'browser', 'site'};

Future<void> main(List<String> arguments) async {
  final chosen = <String>[];
  for (var i = 0; i < arguments.length; i++) {
    if (arguments[i] == '--suite' && i + 1 < arguments.length) {
      chosen.add(arguments[++i]);
    } else {
      final help = arguments[i] == '--help';
      (help ? stdout : stderr).writeln(
        'Usage: dart run tool/check.dart [--suite <name>]...\n'
        'Suites: ${suites.keys.join(', ')}. The default is all but '
        '${onRequest.join(' and ')}.',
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
    for (final name
        in chosen.isEmpty
            ? suites.keys.where((name) => !onRequest.contains(name))
            : chosen)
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

  if (!hasDatabase && waiting.any((step) => step.key.startsWith('protocol'))) {
    stdout.writeln(
      'NOT RUN: tests with PostgreSQL, and those that kill a server, because HEADWATER_TEST_DATABASE is not '
      'set. See CONTRIBUTING.md.',
    );
  }

  // A few steps at a time, to leave the machine usable.
  final workers = (Platform.numberOfProcessors ~/ 2).clamp(1, 4);
  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  stdout.writeln(failed == 0 ? 'All checks passed.' : '$failed failed.');
  exitCode = failed == 0 ? 0 : 1;
}

/// Checks an app the way a user would run it.
Future<String?> checkApp(String app) async {
  final directory = p.join(root.path, app);
  return await run(['pub', 'get'], directory, flutter) ??
      await run(['analyze', '--fatal-infos'], directory) ??
      await run(['test'], directory, flutter);
}

final _server = p.join(root.path, 'server', 'node');
final _site = p.join(root.path, 'site');

/// Builds the documentation site, without the demo, and checks its links.
Future<String?> checkSite() async =>
    await installNpm(_site) ??
    await run(['test'], _site, 'npm') ??
    await run(['run', 'build'], _site, 'npm') ??
    await run(['run', 'links'], _site, 'npm');

/// Installs what the server needs for its tests, once.
final Future<String?> _npmReady = installNpm(_server);

/// Installs the npm packages of [directory], unless they are there.
Future<String?> installNpm(String directory) async {
  final lock = File(p.join(directory, 'package-lock.json'));
  final installed = File(
    p.join(directory, 'node_modules', '.package-lock.json'),
  );
  if (installed.existsSync() &&
      !lock.lastModifiedSync().isAfter(installed.lastModifiedSync())) {
    return null;
  }
  return run(['ci', '--ignore-scripts'], directory, 'npm');
}

Future<String?> npm(List<String> arguments) async =>
    await _npmReady ?? await run(arguments, _server, 'npm');

/// Tests a server from outside. It is killed, so it needs a database.
Future<String?> conformance(
  FutureOr<String> Function(String work) build,
  List<String> arguments,
) async {
  if (!hasDatabase) return null;
  final work = Directory.systemTemp.createTempSync('headwater_conformance');
  try {
    final program = await build(work.path);
    final socket = await ServerSocket.bind('127.0.0.1', 0);
    final port = socket.port;
    await socket.close();
    final name = 'headwater_check_$port';
    final problem = await run([
      'run',
      'headwater_conformance',
      '--slow',
      '--url',
      'http://127.0.0.1:$port/sync',
      '--',
      program,
      ...arguments,
      name,
      '$port',
    ]);
    // It was killed, so it left its database.
    final server = await Process.start(program, [...arguments, name, '$port']);
    try {
      await server.stdout.first;
      final client = HttpClient();
      final request = await client.post('127.0.0.1', port, '/control');
      request.write('{"do":"close"}');
      await (await request.close()).drain<void>();
      client.close();
    } finally {
      server.kill(ProcessSignal.sigkill);
    }
    return problem;
  } finally {
    work.deleteSync(recursive: true);
  }
}

final hasDatabase = Platform.environment.containsKey('HEADWATER_TEST_DATABASE');

/// Builds the server package and loads it as an app would.
Future<String?> serverPackage() async =>
    await npm(['run', 'build']) ??
    await run(
      [
        '--input-type=module',
        '--eval',
        '''
import { SyncServer } from 'headwater-server';
import { MemoryStore } from 'headwater-server/testing';
import { PostgresStore } from 'headwater-server/postgres';
new PostgresStore({});
const sync = new SyncServer({
  store: new MemoryStore(),
  authenticate: () => ({ partition: 'a', principal: 'b' }),
  feeds: { a: { collections: ['a'] } },
  operations: {},
});
const answer = await sync.handle(new Request('http://a/sync/v1/pull?feed=a'));
if (answer.status !== 200) process.exit(1);
''',
      ],
      _server,
      'node',
    );

bool usesFlutter(String directory) =>
    flutterPackages.contains(p.basename(directory));

/// Directories in the workspace that have tests.
List<String> testDirectories() => [
  p.join(root.path, 'benchmarks'),
  for (final group in ['packages', 'examples'])
    for (final dir
        in Directory(p.join(root.path, group))
            .listSync()
            .whereType<Directory>()
            .where((d) => Directory(p.join(d.path, 'test')).existsSync())
            .where((d) => !apps.map(p.basename).contains(p.basename(d.path))))
      dir.path,
]..sort();

/// Packages that must also work on the web, without those that use Flutter.
Iterable<String> webDirectories() => testDirectories().where(
  (d) =>
      d.contains('packages') &&
      !usesFlutter(d) &&
      !vmPackages.contains(p.basename(d)),
);

String? list(List<String> problems) =>
    problems.isEmpty ? null : problems.map((x) => '  $x').join('\n');

Future<String?> run(
  List<String> arguments, [
  String? directory,
  String? command,
]) async {
  final result = await Process.run(
    command ?? dart,
    arguments,
    runInShell: Platform.isWindows,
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
  drift: ^2.34.0
  headwater: ${package('headwater')}
  headwater_dio: ${package('headwater_dio')}
  headwater_devtools: ${package('headwater_devtools')}
  headwater_drift: ${package('headwater_drift')}
  headwater_entities: ${package('headwater_entities')}
  headwater_protocol: ${package('headwater_protocol')}
  headwater_realtime: ${package('headwater_realtime')}
  headwater_server: ${package('headwater_server')}
  headwater_sync: ${package('headwater_sync')}
dependency_overrides:
  headwater: ${package('headwater')}
  headwater_core: ${package('headwater_core')}
  headwater_dio: ${package('headwater_dio')}
  headwater_realtime: ${package('headwater_realtime')}
  headwater_sync: ${package('headwater_sync')}
''');
    final web = File(p.join(work.path, 'bin', 'web.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('''
import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_dio/headwater_dio.dart';
import 'package:headwater_devtools/headwater_devtools.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_entities/headwater_entities.dart';
import 'package:headwater_protocol/headwater_protocol.dart';
import 'package:headwater_realtime/headwater_realtime.dart';
import 'package:headwater_sync/headwater_sync.dart';

void main() => print([
  connectDevTools,
  DataClient(config: ClientConfig(entities: EntityStore())),
  Dio().fetchQuery<int>,
  DriftCacheStore.new,
  HeadwaterServer.new,
  LiveHub.new,
  LiveSocket.new,
  SyncEngine.new,
  DriftSyncStore.new,
]);
''');
    final main = File(p.join(work.path, 'bin', 'main.dart'))
      ..writeAsStringSync('''
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_dio/headwater_dio.dart';
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_sync/headwater_sync.dart';

Future<void> main() async {
  final database = HeadwaterDatabase(NativeDatabase.memory());
  final config = ClientConfig(store: DriftCacheStore(database));
  final client = DataClient(config: config);
  var calls = 0;
  final query = DataQuery<int>(
    key: QueryKey(['answer']),
    fetcher: (_) async => ++calls,
    codec: JsonValueCodec(
      schema: 'answer',
      toJson: (value) => value,
      fromJson: (json) => json! as int,
    ),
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
  final restarted = DataClient(config: config);
  final saved = await restarted.fetch(query);
  final notes = SyncCollection<String>(
    name: 'notes',
    id: (note) => note,
    toJson: (note) => {'text': note},
    fromJson: (json) => json['text']! as String,
  );
  final write = SyncOperation<String>(
    name: 'write',
    toJson: (note) => {'text': note},
    fromJson: (json) => json['text']! as String,
    changes: (note) => [notes.put(note)],
  );
  final sync = SyncEngine(
    restarted,
    store: DriftSyncStore(database),
    backend: SyncBackend(send: (_, _) async => const SendAccepted()),
    collections: [notes],
    operations: [write],
  );
  await sync.add(write, 'hello');
  final isSent = (await sync.syncNow()).isDone;
  await sync.close();
  await restarted.close();
  await database.close();
  print('\$values \$calls \$problem \$saved \$isSent');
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
        for (final name in ['meta', 'dio', 'drift']) {
          final version = RegExp('  $name:[\\s\\S]*?version: "([^"]+)"');
          final found = version.firstMatch(lock)?.group(1);
          stdout.writeln('     lowest $name: $found');
        }
      }

      final result = await Process.run(dart, [
        'run',
        main.path,
      ], workingDirectory: work.path);
      // Older versions of Dart print this without a line break.
      final output = '${result.stdout}'.replaceAll(
        'Running build hooks...',
        '',
      );
      if (output.trim() != '[1, 1] 1 offline 1 true') {
        return 'Unexpected output after pub $resolve: '
            '${result.stdout}${result.stderr}';
      }
    }
    return await run(['compile', 'js', '-o', 'out.js', web.path], work.path);
  } finally {
    work.deleteSync(recursive: true);
  }
}
