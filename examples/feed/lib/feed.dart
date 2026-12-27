import 'package:drift/drift.dart' show QueryExecutor;
import 'package:headwater_drift/headwater_drift.dart';
import 'package:headwater_entities/headwater_entities.dart';
import 'package:headwater_flutter/headwater_flutter.dart';

import 'feed_api.dart';

final authors = EntityType<Author>(
  'author',
  id: (author) => author.id,
  revision: (author) => author.version,
);

final articles = EntityType<Article>(
  'article',
  id: (article) => article.id,
  revision: (article) => article.version,
  // The list leaves out the body. Do not lose the one that is there.
  merge: (current, newer) => newer.copyWith(body: newer.body ?? current.body),
  parts: [
    EntityPart.of(
      authors.one,
      get: (article) => article.author,
      set: (article, author) => article.copyWith(author: author),
    ),
  ],
);

/// All of the app's data.
class Feed {
  Feed(QueryExecutor executor, this.api)
    : _database = HeadwaterDatabase(executor);

  final FeedApi api;
  final HeadwaterDatabase _database;
  final EntityStore records = EntityStore();
  late final DataClient client = DataClient(
    config: ClientConfig(
      entities: records,
      store: DriftCacheStore(_database),
      defaultPolicy: const QueryPolicy(retry: RetryPolicy.none()),
    ),
  );

  InfiniteDataQuery<Article, int> search(String text) => InfiniteDataQuery(
    key: QueryKey(['articles', text]),
    fetchPage: (_, before) => api.search(text, before),
    idOf: (article) => article.id,
    maxPages: 6,
    entities: articles.list,
    codec: DataPage.jsonCodec(
      schema: 'articles',
      toJson: (article) => article.toJson(),
      fromJson: Article.fromJson,
    ),
  );

  DataQuery<Article> article(int id) => DataQuery(
    key: QueryKey(['article', id]),
    fetcher: (_) => api.article(id),
    entities: articles.one,
  );

  late final _rename = DataMutation<({int id, String title}), Article>(
    send: (input, _) => api.rename(input.id, input.title),
    lane: (input) => 'article ${input.id}',
    edits: (input) => [
      articles.patch(input.id, (a) => a.copyWith(title: input.title)),
    ],
    results: (article, _) => [articles.put(article)],
  );

  late final _renameAuthor = DataMutation<({String id, String name}), Author>(
    send: (input, _) => api.renameAuthor(input.id, input.name),
    lane: (input) => 'author ${input.id}',
    edits: (input) => [
      authors.patch(input.id, (a) => a.copyWith(name: input.name)),
    ],
    results: (author, _) => [authors.put(author)],
  );

  Future<MutationOutcome<Article>> rename(int id, String title) =>
      client.mutate(_rename, (id: id, title: title)).outcome;

  Future<MutationOutcome<Author>> renameAuthor(String id, String name) =>
      client.mutate(_renameAuthor, (id: id, name: name)).outcome;

  Future<void> close() async {
    await client.close();
    await _database.close();
  }
}
