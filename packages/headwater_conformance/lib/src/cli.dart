import 'dart:io';

import 'package:args/args.dart';

import 'checks.dart';
import 'runner.dart';
import 'server.dart';

final _parser = ArgParser()
  ..addOption(
    'url',
    help: 'The address of the server, in front of /v1.',
    defaultsTo: 'http://127.0.0.1:8080/sync',
  )
  ..addOption(
    'control',
    help: 'Where it takes actions. The default is /control on the same server.',
  )
  ..addMultiOption('only', help: 'Run only these checks.', valueHelp: 'names')
  ..addMultiOption('skip', help: 'Leave these checks out.', valueHelp: 'names')
  ..addFlag('slow', help: 'Also run slow checks.', negatable: false)
  ..addFlag('list', help: 'List all checks.', negatable: false)
  ..addFlag('help', abbr: 'h', help: 'Show this text.', negatable: false);

const _usage = '''
Tests whether a server follows the headwater sync protocol.

  headwater_conformance [options]                      a server that runs already
  headwater_conformance [options] -- <command>         starts the server and kills
                                                       it, which tests more
''';

/// Runs the command, and returns the exit code: 0 if the server is right, 1 if
/// it is not, 64 if the arguments are wrong.
Future<int> runCommand(List<String> arguments) async {
  final ArgResults options;
  try {
    options = _parser.parse(arguments);
  } on FormatException catch (error) {
    stderr.writeln('${error.message}\n\n$_usage\n${_parser.usage}');
    return 64;
  }
  if (options.flag('help')) {
    stdout.writeln('$_usage\n${_parser.usage}');
    return 0;
  }
  if (options.flag('list')) {
    for (final check in allChecks) {
      stdout.writeln('${check.name.padRight(24)}${check.about}');
    }
    return 0;
  }
  final only = options.multiOption('only').toSet();
  final skip = options.multiOption('skip').toSet();
  final unknown = {
    ...only,
    ...skip,
  }.difference({for (final check in allChecks) check.name});
  final url = _parse(options.option('url')!);
  final control = options.option('control');
  final controlUrl = control == null
      ? url?.resolve('/control')
      : _parse(control);
  if (unknown.isNotEmpty || url == null || controlUrl == null) {
    stderr.writeln(
      unknown.isNotEmpty
          ? 'There is no check with the name ${unknown.join(', ')}. Use --list.'
          : 'An address must start with http:// or https://.',
    );
    return 64;
  }

  final server = TestServer(
    url: url,
    control: controlUrl,
    command: options.rest.isEmpty ? null : options.rest,
  );
  final counts = <CheckStatus, int>{};
  try {
    await server.start();
    await for (final result in runChecks(
      server,
      withSlow: options.flag('slow'),
      checks: [
        for (final check in allChecks)
          if ((only.isEmpty || only.contains(check.name)) &&
              !skip.contains(check.name))
            check,
      ],
    )) {
      counts.update(result.status, (count) => count + 1, ifAbsent: () => 1);
      final name = result.check.name;
      final seconds = (result.time?.inMilliseconds ?? 0) / 1000;
      stdout.writeln(switch (result.status) {
        CheckStatus.passed => 'ok    $name (${seconds.toStringAsFixed(1)}s)',
        CheckStatus.skipped => 'skip  $name: ${result.reason}',
        CheckStatus.failed =>
          'FAIL  $name\n'
              '      ${result.check.about}\n'
              '      ${result.reason}',
      });
    }
  } on CheckFailed catch (failure) {
    stderr.writeln(failure.message);
    return 1;
  } on ProcessException catch (error) {
    stderr.writeln('The server cannot be started: ${error.message}');
    return 1;
  } finally {
    await server.close();
  }
  int count(CheckStatus status) => counts[status] ?? 0;
  stdout.writeln(
    '\n${count(CheckStatus.passed)} passed, ${count(CheckStatus.failed)} failed, '
    '${count(CheckStatus.skipped)} skipped, ${skip.length} left out.',
  );
  return count(CheckStatus.failed) == 0 ? 0 : 1;
}

Uri? _parse(String text) {
  final uri = Uri.tryParse(text.replaceFirst(RegExp(r'/+$'), ''));
  return uri != null && uri.host.isNotEmpty && uri.scheme.startsWith('http')
      ? uri
      : null;
}
