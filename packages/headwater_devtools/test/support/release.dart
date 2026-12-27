import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/headwater_devtools.dart';

/// Compiled as a release build by a test.
Future<void> main() async {
  final client = DataClient();
  final connection = connectDevTools(client);
  final query = DataQuery<int>(key: QueryKey(['a']), fetcher: (_) => 1);
  print('${connection.recorder} ${await client.fetch(query)}');
  connection.close();
  await client.close();
}
