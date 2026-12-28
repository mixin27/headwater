import 'package:headwater/headwater.dart';
import 'package:headwater_sync/headwater_sync.dart';

import 'offline.dart' show sync;
import 'shop.dart';

// #region client
final client = DataClient(
  scope: const DataScope(tenant: 'shop7', principal: 'anna'),
  config: ClientConfig(
    // Runs once, however many requests were refused. Return true to send
    // them again.
    onUnauthenticated: (scope) => auth.refreshToken(),
  ),
);
// #endregion

// #region change
Future<void> signOut() => client.changeScope(const DataScope());

Future<void> signIn(String shop, String user) =>
    client.changeScope(DataScope(tenant: shop, principal: user));
// #endregion

// #region clear
Future<bool> forgetUser(DataScope user) async {
  final List<OutboxEntry> unfinished = await sync.unfinished(user);
  if (unfinished.isNotEmpty) return false; // these writes exist nowhere else
  await sync.clear(user);
  return true;
}

// #endregion
