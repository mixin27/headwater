import 'dart:io';
import 'dart:isolate';

import 'package:stream_channel/stream_channel.dart';

/// Copies the files that a database in a browser needs to where the test server
/// finds them. Drift contains both, so they fit its version.
Future<void> hybridMain(StreamChannel<Object?> channel) async {
  final library = await Isolate.resolvePackageUri(
    Uri.parse('package:drift/drift.dart'),
  );
  final target = Directory('build/web_files')..createSync(recursive: true);
  for (final (from, name) in [
    ('drift_worker.js', 'drift_worker.js'),
    ('extension/devtools/build/sqlite3.wasm', 'sqlite3.wasm'),
  ]) {
    final file = File.fromUri(library!.resolve('../$from'));
    file.copySync('${target.path}/$name');
  }
  channel.sink.add('ready');
  await channel.sink.close();
}
