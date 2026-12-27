import 'dart:io';

import 'package:headwater_conformance/src/cli.dart';

Future<void> main(List<String> arguments) async {
  final code = await runCommand(arguments);
  await stdout.flush();
  exit(code);
}
