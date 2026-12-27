import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import 'article_cubit.dart';
import 'feed.dart';

class ArticleScreen extends StatelessWidget {
  const ArticleScreen({required this.feed, required this.id, super.key});

  final Feed feed;
  final int id;

  Future<void> _edit(
    BuildContext context,
    String label,
    String text,
    void Function(String text) save,
  ) async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) => _EditDialog(label: label, text: text),
    );
    if (result != null && result.isNotEmpty && result != text) save(result);
  }

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => ArticleCubit(feed, id),
    child: Scaffold(
      appBar: AppBar(title: const Text('Article')),
      body: BlocBuilder<ArticleCubit, ArticleState>(
        builder: (context, state) {
          final article = state.article;
          if (article == null) {
            return const Center(child: CircularProgressIndicator());
          }
          final cubit = context.read<ArticleCubit>();
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              ListTile(
                title: Text(article.title),
                trailing: IconButton(
                  tooltip: 'Edit title',
                  icon: const Icon(Icons.edit),
                  onPressed: () =>
                      _edit(context, 'Title', article.title, cubit.rename),
                ),
              ),
              ListTile(
                title: Text(article.author.name),
                subtitle: const Text('Author'),
                trailing: IconButton(
                  tooltip: 'Edit author',
                  icon: const Icon(Icons.edit),
                  onPressed: () => _edit(
                    context,
                    'Author',
                    article.author.name,
                    cubit.renameAuthor,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(article.body ?? 'Loading the text'),
              ),
              if (state.isSaving)
                const ListTile(title: Text('Saving'))
              else if (state.message case final message?)
                ListTile(
                  leading: const Icon(Icons.error_outline),
                  title: Text(message),
                ),
            ],
          );
        },
      ),
    ),
  );
}

class _EditDialog extends StatefulWidget {
  const _EditDialog({required this.label, required this.text});

  final String label;
  final String text;

  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  late final _controller = TextEditingController(text: widget.text);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    content: TextField(
      controller: _controller,
      autofocus: true,
      decoration: InputDecoration(labelText: widget.label),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text.trim()),
        child: const Text('Save'),
      ),
    ],
  );
}
