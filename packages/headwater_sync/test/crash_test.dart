@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:test/test.dart';

import 'support/shop.dart';

/// Kills a real process that saves in a real database, again and again.
void main() {
  test('a till that is killed loses no sale and sells none twice', () async {
    final directory = Directory.systemTemp.createTempSync('headwater_till');
    addTearDown(() => directory.deleteSync(recursive: true));
    final random = Random(1);
    final applied = <String>[];
    final log = <List<Object?>>[
      ['products', 'a', const Product('a', stock: 100000).toJson(), 1],
    ];
    Process? till;
    var killsAfterCommit = 0;
    var repeats = 0;

    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final body = jsonDecode(await utf8.decodeStream(request)) as Json;
      Json answer;
      if (request.uri.path == '/pull') {
        final from = int.parse(body['cursor'] as String? ?? '0');
        final page = log.skip(from).take(7).toList();
        answer = {
          'records': page,
          'cursor': '${from + page.length}',
          'hasMore': from + page.length < log.length,
        };
      } else {
        final id = body['id']! as String;
        if (applied.contains(id)) {
          repeats++;
          answer = {'records': <Object?>[]};
        } else {
          applied.add(id);
          final [_, input] =
              (body['operations']! as List<Object?>).single! as List<Object?>;
          final last = log.lastWhere((record) => record.first == 'products');
          final product = Product.fromJson(last[2]! as Json);
          final records = [
            [
              'products',
              'a',
              product.copyWith(stock: product.stock - 1).toJson(),
              (last[3]! as int) + 1,
            ],
            ['sales', id, input, 1],
          ];
          log.addAll(records);
          answer = {'records': records};
          // Every now and then the till dies before it gets the answer.
          if (till != null && applied.length % 11 == 0) {
            killsAfterCommit++;
            till.kill(ProcessSignal.sigkill);
          }
        }
      }
      request.response.write(jsonEncode(answer));
      await request.response.close().catchError((_) => null);
    });

    // Compiled once, so that each start is fast. Unlike `dart compile`, this
    // brings the SQLite of the `sqlite3` package, not that of the system.
    final compiled = await Process.run(Platform.resolvedExecutable, [
      'build',
      'cli',
      '--target',
      'test/support/till.dart',
      '--output',
      '${directory.path}/till',
    ]);
    expect(compiled.exitCode, 0, reason: '${compiled.stderr}');
    if (!Directory('${directory.path}/till/bundle/lib').existsSync()) {
      final [major, minor, ...] = Platform.version.split('.');
      final isOld = int.parse(major) == 3 && int.parse(minor) < 14;
      expect(isOld, isTrue, reason: 'The build has no SQLite.');
      return markTestSkipped('Before 3.14, Dart builds no dev dependencies.');
    }

    final program =
        '${directory.path}/till/bundle/bin/till${Platform.isWindows ? '.exe' : ''}';

    Future<Process> start(int run, String mode) => Process.start(program, [
      '${directory.path}/data.sqlite',
      '${server.port}',
      '$run',
      mode,
    ]);

    final receipts = <String>[];
    for (var run = 0; run < 12; run++) {
      final process = await start(run, 'sell');
      final errors = process.stderr.transform(utf8.decoder).join();
      // Counted, not timed, so that a slow computer does the same.
      final last = receipts.length + 10 + random.nextInt(40);
      final lines = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            receipts.add(line);
            if (receipts.length == last) {
              Timer(
                Duration(milliseconds: random.nextInt(5)),
                () => process.kill(ProcessSignal.sigkill),
              );
            }
          })
          .asFuture<void>();
      till = process;
      await process.exitCode;
      till = null;
      await lines;
      expect(await errors, isEmpty);
    }
    final process = await start(12, 'finish');
    final output = await process.stdout.transform(utf8.decoder).join();
    final result = jsonDecode(output) as Json;

    printOnFailure(
      '$repeats repeats, ${receipts.length} receipts, $killsAfterCommit kills',
    );
    expect(receipts.length, greaterThan(100));
    expect(killsAfterCommit, greaterThan(2));
    expect(repeats, greaterThan(0));
    expect(result['integrity'], 'ok');
    expect(applied.toSet(), containsAll(receipts), reason: 'no sale is lost');
    expect(applied.toSet(), hasLength(applied.length), reason: 'none is twice');
    expect(result['stock'], 100000 - applied.length);
    expect(result['sales'], unorderedEquals(applied));
    expect(result['confirmed'], unorderedEquals(applied));
    // At most one sale per run was saved without a receipt.
    expect(applied.length - receipts.length, inInclusiveRange(0, 12));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
