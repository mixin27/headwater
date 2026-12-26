import 'dart:io';

import 'package:drift/native.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';

/// Loads and saves values, then ends without closing anything.
Future<void> main(List<String> arguments) async {
  final client = DataClient(
    config: ClientConfig(
      store: DriftCacheStore(
        HeadwaterDatabase(NativeDatabase(File(arguments.single))),
      ),
    ),
  );
  for (var i = 0; ; i++) {
    await client.refresh(
      DataQuery<int>(
        key: QueryKey(['number']),
        fetcher: (_) => i,
        codec: JsonValueCodec(
          schema: 'number',
          toJson: (n) => n,
          fromJson: (json) => json! as int,
        ),
      ),
    );
    if (i == 20) stdout.writeln('ready');
    // Lets the disk catch up, so the kill lands between or inside writes.
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}
