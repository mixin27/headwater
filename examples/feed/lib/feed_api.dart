import 'package:headwater_flutter/headwater_flutter.dart';

/// Who wrote an article. Many articles share one author.
class Author {
  const Author({required this.id, required this.name, required this.version});

  factory Author.fromJson(Object? json) {
    final map = json! as Map<String, Object?>;
    return Author(
      id: map['id']! as String,
      name: map['name']! as String,
      version: map['version']! as int,
    );
  }

  final String id;
  final String name;

  /// Goes up with every change on the server.
  final int version;

  Author copyWith({String? name, int? version}) =>
      Author(id: id, name: name ?? this.name, version: version ?? this.version);

  Object toJson() => {'id': id, 'name': name, 'version': version};
}

class Article {
  const Article({
    required this.id,
    required this.title,
    required this.author,
    required this.version,
    this.body,
  });

  factory Article.fromJson(Object? json) {
    final map = json! as Map<String, Object?>;
    return Article(
      id: map['id']! as int,
      title: map['title']! as String,
      author: Author.fromJson(map['author']),
      version: map['version']! as int,
      body: map['body'] as String?,
    );
  }

  final int id;
  final String title;
  final Author author;
  final int version;

  /// Only the detail request returns it.
  final String? body;

  Article copyWith({
    String? title,
    Author? author,
    int? version,
    String? body,
  }) => Article(
    id: id,
    title: title ?? this.title,
    author: author ?? this.author,
    version: version ?? this.version,
    body: body ?? this.body,
  );

  Object toJson() => {
    'id': id,
    'title': title,
    'author': author.toJson(),
    'version': version,
    'body': body,
  };
}

/// A simulated server with 2000 articles, newest first.
class FeedApi {
  FeedApi({this.delay = const Duration(milliseconds: 600)});

  static const pageSize = 25;
  static const _topics = ['Coffee', 'Tea', 'Bread', 'Rice', 'Mango'];

  final Duration delay;
  bool online = true;
  bool refusesChanges = false;
  int requests = 0;

  final Map<String, Author> _authors = {
    for (final (i, name) in ['Aye', 'Min', 'Su', 'Zaw'].indexed)
      'a$i': Author(id: 'a$i', name: name, version: 1),
  };
  late final Map<int, Article> _articles = {
    for (var id = 2000; id > 0; id--)
      id: Article(
        id: id,
        title: '${_topics[id % _topics.length]} news $id',
        author: _authors['a${id % _authors.length}']!,
        version: 1,
      ),
  };

  Future<void> _answer() async {
    await Future<void>.delayed(delay);
    if (!online) throw const TransportFailure(TransportProblem.offline);
    requests++;
  }

  Article _read(Article article) =>
      article.copyWith(author: _authors[article.author.id]);

  /// Returns the articles that are older than [before].
  Future<DataPage<Article, int>> search(String text, int? before) async {
    await _answer();
    final found = _articles.values
        .where((article) => before == null || article.id < before)
        .where((a) => a.title.toLowerCase().contains(text.toLowerCase()))
        .take(pageSize + 1)
        .toList();
    final items = found.take(pageSize).map(_read).toList();
    return DataPage(
      items: items,
      next: found.length > pageSize ? items.last.id : null,
    );
  }

  Future<Article> article(int id) async {
    await _answer();
    return _read(_articles[id]!).copyWith(
      body: 'This is the text of article $id. Only this page loads it.',
    );
  }

  Future<Article> rename(int id, String title) async {
    await _answer();
    if (refusesChanges) throw const RejectedFailure(code: 'refused');
    final old = _articles[id]!;
    return _read(
      _articles[id] = old.copyWith(title: title, version: old.version + 1),
    );
  }

  Future<Author> renameAuthor(String id, String name) async {
    await _answer();
    if (refusesChanges) throw const RejectedFailure(code: 'refused');
    final old = _authors[id]!;
    return _authors[id] = old.copyWith(name: name, version: old.version + 1);
  }
}
