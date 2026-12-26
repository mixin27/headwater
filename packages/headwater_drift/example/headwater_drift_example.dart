import 'dart:io';

import 'package:drift/native.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_drift/headwater_drift.dart';

Future<void> main() async {
  final folder = Directory.systemTemp.createTempSync('headwater');
  final file = File('${folder.path}/cache.db');

  // Two rounds with the same file, like closing and opening an app.
  for (final isOnline in [true, false]) {
    final database = HeadwaterDatabase(NativeDatabase(file));
    final client = DataClient(
      config: ClientConfig(store: DriftCacheStore(database)),
    );
    final greeting = DataQuery<String>(
      key: QueryKey(['greeting']),
      fetcher: (context) => isOnline
          ? 'Hello'
          : throw const TransportFailure(TransportProblem.offline),
      codec: JsonValueCodec(
        schema: 'greeting',
        toJson: (text) => text,
        fromJson: (json) => json! as String,
      ),
    );
    final value = await client.fetch(greeting);
    print('${isOnline ? 'Online' : 'Offline'}: $value');
    await client.close();
    await database.close();
  }

  folder.deleteSync(recursive: true);
}
