@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:headwater_conformance/headwater_conformance.dart';
import 'package:headwater_conformance/src/cli.dart';
import 'package:headwater_conformance/src/fixtures.dart';
import 'package:headwater_conformance/src/fixtures.g.dart';
import 'package:test/test.dart';

/// Answers every request with [answer].
Future<TestServer> serve(void Function(HttpRequest request) answer) async {
  final http = await HttpServer.bind('127.0.0.1', 0);
  http.listen((request) async {
    await request.drain<void>();
    answer(request);
    await request.response.close();
  });
  final server = TestServer(
    url: Uri.parse('http://127.0.0.1:${http.port}/sync'),
    control: Uri.parse('http://127.0.0.1:${http.port}/control'),
  );
  addTearDown(() async {
    await server.close();
    await http.close(force: true);
  });
  return server;
}

void main() {
  test('each check has a name of its own', () {
    final names = [for (final check in allChecks) check.name];
    expect(names.toSet(), hasLength(names.length));
    expect(names, containsAll(fixtures.keys));
  });

  test('the fixtures are those of the protocol', () {
    final files = Directory('../../protocol/v1/fixtures').listSync();
    expect(fixtures, hasLength(files.length));
    for (final file in files.cast<File>()) {
      final name = file.uri.pathSegments.last.replaceFirst('.json', '');
      expect(
        jsonDecode(fixtures[name]!),
        jsonDecode(file.readAsStringSync()),
        reason: 'Run: dart run tool/fixtures.dart',
      );
    }
  });

  group('an answer is compared', () {
    void expectFailure(Object? expected, Object? actual, String message) {
      expect(
        () => compare(expected, actual, {}, 'it'),
        throwsA(
          isA<CheckFailed>().having((e) => e.message, 'message', message),
        ),
      );
    }

    test('with all fields', () {
      compare({'a': 1, 'b': null}, {'b': null, 'a': 1.0}, {}, 'it');
      expectFailure({'a': 1}, {'a': 2}, 'it.a: expected 1, got 2');
      expectFailure({'a': null}, <String, Object?>{}, 'it.a: is missing');
      expectFailure(<String, Object?>{}, {
        'a': null,
      }, 'it.a: is not expected, but there is null');
      expectFailure([1], [1, 2], 'it: expected 1 entries, got 2: [1,2]');
      expectFailure({'a': 1}, null, 'it: expected {"a":1}, got null');
    });

    test('without the order of records and writes', () {
      Map<String, Object?> page(List<String> ids) => {
        'records': [
          for (final id in ids) {'collection': 'c', 'id': id},
        ],
        'writes': ids,
      };
      compare(page(['1', '2']), page(['2', '1']), {}, 'it');
      expectFailure(
        {
          'results': [1, 2],
        },
        {
          'results': [2, 1],
        },
        'it.results[0]: expected 1, got 2',
      );
    });

    test('with values from before', () {
      final saved = <String, Object?>{};
      compare({r'$save': 'cursor'}, 'x', saved, 'it');
      compare({r'$use': 'cursor'}, 'x', saved, 'it');
      expect(
        () => compare({r'$use': 'cursor'}, 'y', saved, 'it'),
        throwsA(isA<CheckFailed>()),
      );
      expectFailure(
        {r'$save': 'cursor'},
        '',
        'it: expected "some text", got ""',
      );
      compare({r'$any': 'number'}, 1.5, saved, 'it');
      expectFailure(
        {r'$any': 'number'},
        '1',
        'it: expected "a number", got "1"',
      );
    });
  });

  test('a server that answers nonsense fails each check, and none stops '
      'the others', () async {
    for (final text in ['{}', '[]', 'null', '<html>', '{"results":[7]}']) {
      final server = await serve((request) => request.response.write(text));
      final results = await runChecks(server).toList();
      expect(results, hasLength(allChecks.length));
      for (final result in results) {
        final CheckResult(:check, :status, :reason) = result;
        expect(
          status,
          check.needsCrash || check.isSlow
              ? CheckStatus.skipped
              : CheckStatus.failed,
          reason: check.name,
        );
        expect(reason, isNotEmpty);
      }
    }
  });

  test('a server without the needed actions is told so', () async {
    final server = await serve((request) {
      if (request.uri.path == '/control') request.response.statusCode = 404;
    });
    final result = await runChecks(server).first;
    expect(result.reason, contains('The server cannot do {do: reset}: 404'));
  });

  test('the command says what is wrong with its arguments', () async {
    expect(await runCommand(['--wrong']), 64);
    expect(await runCommand(['--only', 'nothing']), 64);
    expect(await runCommand(['--url', 'localhost']), 64);
    expect(await runCommand(['--help']), 0);
    expect(await runCommand(['--list']), 0);
  });

  test('a server that ends or cannot be started is a failure', () async {
    const url = ['--url', 'http://127.0.0.1:9/sync'];
    expect(
      await runCommand([
        ...url,
        '--',
        Platform.resolvedExecutable,
        '--version',
      ]),
      1,
    );
    expect(await runCommand([...url, '--', 'no-such-program']), 1);
  });
}
