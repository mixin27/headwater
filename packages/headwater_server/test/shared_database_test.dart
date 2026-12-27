@TestOn('vm')
@Tags(['node'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:headwater_conformance/headwater_conformance.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

import 'support/postgres.dart';
import 'support/requests.dart' show product, sell;
import 'support/shop_app.dart';

/// A server for Node.js and one for Dart use the same tables.
void main() {
  test('Node.js and Dart can share a database', () async {
    // Not `skip`, because `--run-skipped` would run it all the same.
    if (databaseUrl == null) return markTestSkipped('No database');
    final database = await TestDatabase.open();
    final app = ShopApp.inPostgres(database);
    final http = await shelf_io.serve(app.handle, '127.0.0.1', 0);
    final process = await Process.start('node', [
      '../../server/node/test/support/shop_server.ts',
      database.name,
    ]);
    addTearDown(() async {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
      await app.close();
      await http.close(force: true);
      await database.close();
    });
    final port = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first;
    TestServer serverAt(Object port) {
      final server = TestServer(
        url: Uri.parse('http://127.0.0.1:$port/sync'),
        control: Uri.parse('http://127.0.0.1:$port/control'),
      );
      addTearDown(server.close);
      return server;
    }

    final servers = [serverAt(port), serverAt(http.port)];
    await servers.first.perform({'do': 'put', 'record': product('1', 1000)});

    // A receipt and a cursor of one are good for the other.
    for (final (i, [first, second]) in [
      servers,
      servers.reversed.toList(),
    ].indexed) {
      final page = (await first.pull())!;
      final write = sell('w-$i', count: 2);
      final result = await first.push([write]);
      expect(result.single['status'], 'applied');
      expect(await second.push([write]), result);
      final next = (await second.pull(cursor: page.cursor))!;
      expect(next.records, hasLength(2));
      expect(next.records.first['writes'], ['w-$i']);
      expect(await first.pull(cursor: next.cursor), isNotNull);

      final events = await first.listen('anna');
      expect((await events.next()).event, 'ready');
      await second.push([sell('hint-$i')]);
      expect((await events.next()).event, 'changed');
      events.close();
    }

    // The same writes at the same time.
    final answers = await Future.wait([
      for (var i = 0; i < 40; i++) servers[i.isEven ? 0 : 1].push([sell('x')]),
    ]);
    expect(answers, everyElement(answers.first));
    final page = (await servers.first.pull())!;
    final stock = page.records.first['value'] as Map<String, Object?>?;
    expect(stock!['stock'], 1000 - 2 * 2 - 2 - 1);
  });
}
