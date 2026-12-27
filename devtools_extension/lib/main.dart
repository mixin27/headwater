import 'package:devtools_extensions/devtools_extensions.dart';
import 'package:material_ui/material_ui.dart';

import 'src/inspector.dart';
import 'src/panel.dart';
import 'src/service.dart';

void main() => runApp(const DevToolsExtension(child: _Extension()));

class _Extension extends StatefulWidget {
  const _Extension();

  @override
  State<_Extension> createState() => _ExtensionState();
}

class _ExtensionState extends State<_Extension> {
  final Inspector _inspector = Inspector(callService)..start();

  @override
  void dispose() {
    _inspector.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: InspectorPanel(_inspector, copy: extensionManager.copyToClipboard),
  );
}
