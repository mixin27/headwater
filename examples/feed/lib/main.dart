import 'dart:async';

import 'package:drift/drift.dart' show QueryExecutor;
import 'package:drift_flutter/drift_flutter.dart';
import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:material_ui/material_ui.dart';

import 'feed.dart';
import 'feed_api.dart';
import 'feed_screen.dart';

void main() => runApp(
  FeedApp(
    api: FeedApi(),
    open: () => driftDatabase(name: 'feed'),
  ),
);

class FeedApp extends StatefulWidget {
  const FeedApp({required this.api, required this.open, super.key});

  final FeedApi api;
  final QueryExecutor Function() open;

  @override
  State<FeedApp> createState() => _FeedAppState();
}

class _FeedAppState extends State<FeedApp> {
  late Feed? _feed = Feed(widget.open(), widget.api);

  /// Closes everything and starts from the saved file, like a new launch.
  Future<void> _restart() async {
    final old = _feed!;
    setState(() => _feed = null);
    await old.close();
    if (!mounted) return;
    setState(() => _feed = Feed(widget.open(), widget.api));
  }

  @override
  void dispose() {
    unawaited(_feed?.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final feed = _feed;
    return MaterialApp(
      title: 'Feed',
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      // Above the navigator, so that every page has the client.
      builder: (context, child) => feed == null
          ? const SizedBox()
          : DataClientScope.value(client: feed.client, child: child!),
      home: feed == null
          ? const Scaffold()
          : FeedScreen(feed: feed, onRestart: _restart),
    );
  }
}
