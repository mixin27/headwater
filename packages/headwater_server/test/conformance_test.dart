@TestOn('vm')
library;

import 'package:headwater_conformance/headwater_conformance.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

import 'support/postgres.dart';
import 'support/shop_app.dart';

/// Runs the checks without killing the server. The suite `protocol` of
/// `tool/check.dart` kills it too.
void main() {
  void testWith(Future<ShopApp> Function() open) {
    late ShopApp app;
    late TestServer server;
    setUpAll(() async {
      app = await open();
      final http = await shelf_io.serve(app.handle, '127.0.0.1', 0);
      server = TestServer(
        url: Uri.parse('http://127.0.0.1:${http.port}/sync'),
        control: Uri.parse('http://127.0.0.1:${http.port}/control'),
      );
      await server.start();
      addTearDown(() async {
        await server.close();
        await app.close();
        await http.close(force: true);
        await app.database?.close();
      });
    });
    for (final check in allChecks) {
      if (check.needsCrash || check.isSlow) continue;
      test(check.name, () async {
        final [result] = await runChecks(server, checks: [check]).toList();
        expect(result.status, CheckStatus.passed, reason: result.reason);
      });
    }
  }

  group('in memory', () => testWith(() async => ShopApp.inMemory()));
  group(
    'in PostgreSQL',
    () => testWith(() async => ShopApp.inPostgres(await TestDatabase.open())),
    skip: databaseUrl == null ? 'No database' : false,
  );

  test('a server that does each write again is found', () async {
    // Each write gets another ID on its way, so none is known.
    var count = 0;
    final app = ShopApp.inMemory();
    final http = await shelf_io.serve(
      (request) async {
        if (!request.url.path.endsWith('push')) return app.handle(request);
        final text = await request.readAsString();
        final id = RegExp('"writes":\\[{"id":"([^"]*)"').firstMatch(text)?[1];
        if (id == null) return app.handle(request.change(body: text));
        final other = '$id-${count++}';
        final response = await app.handle(
          request.change(
            body: text.replaceFirst('"id":"$id"', '"id":"$other"'),
          ),
        );
        final answer = await response.readAsString();
        return response.change(body: answer.replaceAll('"$other"', '"$id"'));
      },
      '127.0.0.1',
      0,
    );
    final server = TestServer(
      url: Uri.parse('http://127.0.0.1:${http.port}/sync'),
      control: Uri.parse('http://127.0.0.1:${http.port}/control'),
    );
    addTearDown(() async {
      await server.close();
      await app.close();
      await http.close(force: true);
    });
    final failed = {
      await for (final result in runChecks(server))
        if (result.status == CheckStatus.failed) result.check.name,
    };
    expect(
      failed,
      containsAll(['push-repeated', 'duplicates-at-once', 'random-histories']),
    );
    expect(failed, isNot(contains('pull-from-start')));
  });
}
