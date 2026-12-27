import 'dart:async';

import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:material_ui/material_ui.dart';

import 'market.dart';
import 'market_screen.dart';
import 'market_server.dart';

void main() => runApp(MarketApp(server: MarketServer()));

class MarketApp extends StatefulWidget {
  const MarketApp({required this.server, super.key});

  final MarketServer server;

  @override
  State<MarketApp> createState() => MarketAppState();
}

class MarketAppState extends State<MarketApp> {
  late final Market market = Market(widget.server);

  @override
  void dispose() {
    unawaited(market.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Market',
    theme: ThemeData(colorSchemeSeed: Colors.teal),
    builder: (context, child) => DataClientScope.value(
      client: market.client,
      live: market.live,
      child: child!,
    ),
    home: MarketScreen(market: market),
  );
}
