import 'dart:async';

import 'package:drift/drift.dart' show QueryExecutor, driftRuntimeOptions;
import 'package:drift_flutter/drift_flutter.dart';
import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:material_ui/material_ui.dart';

import 'outbox_screen.dart';
import 'sell_screen.dart';
import 'shop_server.dart';
import 'till.dart';

void main() => runApp(
  RegisterApp(
    server: ShopServer(),
    // The server starts from nothing each time, so the tills do too.
    open: (till) => driftDatabase(name: 'till_${till}_$_started'),
  ),
);

final int _started = DateTime.now().millisecondsSinceEpoch;

/// Two tills on one screen, to see what one does to the other.
class RegisterApp extends StatefulWidget {
  const RegisterApp({required this.server, required this.open, super.key});

  final ShopServer server;

  /// Opens the file of a till.
  final QueryExecutor Function(int till) open;

  @override
  State<RegisterApp> createState() => _RegisterAppState();
}

class _RegisterAppState extends State<RegisterApp> {
  final List<bool> _connected = [true, true];
  late final List<Till?> _tills = [_start(0), _start(1)];
  int _selected = 0;
  bool _showsOutbox = false;

  @override
  void initState() {
    super.initState();
    // Drift warns about two databases, but each till has its own file.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  }

  Till _start(int number) => Till(
    file: widget.open(number + 1),
    server: widget.server,
    isConnected: () => _connected[number],
  );

  /// Cuts the power of a till and starts it again from its file.
  Future<void> _crash(int number) async {
    final old = _tills[number];
    if (old == null) return;
    setState(() => _tills[number] = null);
    await old.crash();
    if (mounted) setState(() => _tills[number] = _start(number));
  }

  void _setConnected(bool value) {
    setState(() => _connected[_selected] = value);
    if (value) _tills[_selected]?.client.revalidate(spread: Duration.zero);
  }

  Future<void> _setReceipts(bool value) async {
    setState(() => widget.server.keepsReceipts = value);
    // How a till may repeat a request is part of its setup.
    for (final (number, till) in _tills.indexed.toList()) {
      if (till == null) continue;
      setState(() => _tills[number] = null);
      await till.close();
      if (mounted) setState(() => _tills[number] = _start(number));
    }
  }

  @override
  void dispose() {
    for (final till in _tills) {
      unawaited(till?.close());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final till = _tills[_selected];
    final server = widget.server;
    return MaterialApp(
      title: 'Register',
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      home: Scaffold(
        appBar: AppBar(
          title: SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('Till 1')),
              ButtonSegment(value: 1, label: Text('Till 2')),
            ],
            selected: {_selected},
            onSelectionChanged: (value) =>
                setState(() => _selected = value.single),
          ),
          actions: [
            IconButton(
              tooltip: 'Cut the power',
              icon: const Icon(Icons.power_off),
              onPressed: () => _crash(_selected),
            ),
            PopupMenuButton<void>(
              tooltip: 'Server',
              icon: const Icon(Icons.dns),
              itemBuilder: (context) => [
                CheckedPopupMenuItem(
                  checked: server.losesNextAnswer,
                  onTap: () => server.losesNextAnswer = !server.losesNextAnswer,
                  child: const Text('Lose the next answer'),
                ),
                CheckedPopupMenuItem(
                  checked: server.keepsReceipts,
                  onTap: () => _setReceipts(!server.keepsReceipts),
                  child: const Text('Keep receipts'),
                ),
              ],
            ),
          ],
        ),
        body: Column(
          children: [
            SwitchListTile(
              title: const Text('Connected'),
              value: _connected[_selected],
              onChanged: _setConnected,
            ),
            Expanded(
              child: till == null
                  ? const Center(child: CircularProgressIndicator())
                  : DataClientScope.value(
                      // Nothing of one till may stay for the other.
                      key: ObjectKey(till),
                      client: till.client,
                      child: _showsOutbox
                          ? OutboxScreen(till: till)
                          : SellScreen(till: till),
                    ),
            ),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _showsOutbox ? 1 : 0,
          onDestinationSelected: (index) =>
              setState(() => _showsOutbox = index == 1),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.point_of_sale),
              label: 'Sell',
            ),
            NavigationDestination(icon: Icon(Icons.outbox), label: 'Outbox'),
          ],
        ),
      ),
    );
  }
}
