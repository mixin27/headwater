import 'dart:async';

import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:material_ui/material_ui.dart';

import 'article_screen.dart';
import 'feed.dart';
import 'feed_api.dart';

class FeedScreen extends StatefulWidget {
  const FeedScreen({required this.feed, required this.onRestart, super.key});

  final Feed feed;
  final VoidCallback onRestart;

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  FeedApi get _api => widget.feed.api;
  String _text = '';
  Timer? _typing;

  @override
  void dispose() {
    _typing?.cancel();
    super.dispose();
  }

  void _onTyped(String text) {
    _typing?.cancel();
    _typing = Timer(
      const Duration(milliseconds: 300),
      () => setState(() => _text = text.trim()),
    );
  }

  void _setOnline(bool online) {
    setState(() => _api.online = online);
    if (online) widget.feed.client.revalidate(spread: Duration.zero);
  }

  // A method, so that only rows whose article changed are built again.
  Widget _buildRow(BuildContext context, Article article) => ListTile(
    title: Text(article.title),
    subtitle: Text(article.author.name),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ArticleScreen(feed: widget.feed, id: article.id),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Feed'),
      actions: [
        IconButton(
          tooltip: 'Restart',
          icon: const Icon(Icons.restart_alt),
          onPressed: widget.onRestart,
        ),
      ],
    ),
    body: Column(
      children: [
        SwitchListTile(
          title: const Text('Connected'),
          value: _api.online,
          onChanged: _setOnline,
        ),
        SwitchListTile(
          title: const Text('Refuse changes'),
          value: _api.refusesChanges,
          onChanged: (value) => setState(() => _api.refusesChanges = value),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            onChanged: _onTyped,
            decoration: const InputDecoration(
              labelText: 'Search',
              prefixIcon: Icon(Icons.search),
            ),
          ),
        ),
        Expanded(
          child: PagedBuilder(
            query: widget.feed.search(_text),
            builder: (context, snapshot, pager) {
              if (snapshot.isLoading) {
                return const Center(child: CircularProgressIndicator());
              }
              if (!snapshot.hasValue) {
                return Center(
                  child: FilledButton(
                    onPressed: pager.loadNext,
                    child: const Text('Try again'),
                  ),
                );
              }
              return Column(
                children: [
                  Text(switch (snapshot) {
                    PagedSnapshot(isRefreshing: true) => 'Updating',
                    PagedSnapshot(failure: != null) =>
                      'No connection. Showing saved articles',
                    PagedSnapshot(items: []) => 'Nothing found',
                    _ => 'Up to date',
                  }),
                  Expanded(
                    child: RefreshIndicator(
                      onRefresh: pager.refresh,
                      child: PagedListView(
                        pager: pager,
                        snapshot: snapshot,
                        itemBuilder: _buildRow,
                        edgeBuilder: (_, edge, {required isStart}) =>
                            _Edge(edge, isStart: isStart, pager: pager),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    ),
  );
}

class _Edge extends StatelessWidget {
  const _Edge(this.edge, {required this.isStart, required this.pager});

  final PageEdge edge;
  final bool isStart;
  final Pager<Article, int> pager;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 64,
    child: Center(
      child: switch (edge.status) {
        PageEdgeStatus.loading => const CircularProgressIndicator(),
        PageEdgeStatus.failed => TextButton(
          onPressed: isStart ? pager.loadPrevious : pager.loadNext,
          child: const Text('Load more'),
        ),
        PageEdgeStatus.ready || PageEdgeStatus.end => null,
      },
    ),
  );
}
