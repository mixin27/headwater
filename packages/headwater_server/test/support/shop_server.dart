import 'dart:io';

import 'package:shelf/shelf_io.dart' as shelf_io;

import 'postgres.dart';
import 'shop_app.dart';

/// The shop as a program. It prints its port, and ends with the process that
/// started it.
///
/// With HEADWATER_TEST_DATABASE and the name of a database as an argument, it
/// saves in PostgreSQL, else in memory.
Future<void> main(List<String> arguments) async {
  final name = arguments.elementAtOrNull(0) ?? '';
  final port = int.parse(arguments.elementAtOrNull(1) ?? '0');
  final app = name.isEmpty
      ? ShopApp.inMemory()
      : ShopApp.inPostgres(await TestDatabase.open(name));
  final server = await shelf_io.serve(app.handle, '127.0.0.1', port);
  stdout.writeln(server.port);
  await stdin.drain<void>();
  exit(0);
}
