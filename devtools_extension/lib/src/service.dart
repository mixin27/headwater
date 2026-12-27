import 'package:devtools_extensions/devtools_extensions.dart';
import 'package:vm_service/vm_service.dart';

import 'inspector.dart';

/// Calls the connected app through the VM service.
Future<Map<String, Object?>> callService(
  String method,
  Map<String, String> arguments,
) async {
  if (!serviceManager.connectedState.value.connected) {
    throw const Unreachable('No app is connected.');
  }
  try {
    final response = await serviceManager
        .callServiceExtensionOnMainIsolate(method, args: arguments)
        .timeout(const Duration(seconds: 5));
    return response.json ?? const {};
  } on RPCError catch (error) {
    throw Unreachable(
      error.code == RPCErrorKind.kMethodNotFound.code
          ? 'The app does not call connectDevTools.'
          : 'The app did not answer.',
    );
  } on Exception {
    throw const Unreachable('The app did not answer.');
  }
}
