import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/headwater_devtools.dart';

import 'shop.dart';

// #region connect
final client = DataClient();

void setUpClient() {
  connectDevTools(client); // does nothing in release builds
}

final products = DataQuery<List<Product>>(
  key: QueryKey(['products']),
  label: 'products', // the name in DevTools
  fetcher: (context) => api.products(),
);
// #endregion

// #region report
final recorder = DataRecorder(client)..start();

Future<String> reportForSupport() async => (await recorder.report()).toText();
// #endregion
