import 'package:headwater/headwater.dart';
import 'package:headwater_entities/headwater_entities.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

export 'package:headwater/headwater.dart';
export 'package:headwater_entities/headwater_entities.dart';
export 'package:headwater_testing/headwater_testing.dart';

const alice = DataScope(principal: 'alice');
const bob = DataScope(principal: 'bob');
const offline = TransportFailure(TransportProblem.offline);

typedef Author = ({String id, String name, int? version});

class Article {
  const Article(
    this.id,
    this.title, {
    this.likes = 0,
    this.version,
    this.author,
  });

  final String id;
  final String title;
  final int likes;
  final int? version;
  final Author? author;

  Article copyWith({String? title, int? likes, int? version, Author? author}) =>
      Article(
        id,
        title ?? this.title,
        likes: likes ?? this.likes,
        version: version ?? this.version,
        author: author ?? this.author,
      );

  @override
  bool operator ==(Object other) =>
      other is Article && other.toString() == toString();

  @override
  int get hashCode => toString().hashCode;

  @override
  String toString() =>
      '$id:$title/$likes'
      '${version == null ? '' : '@$version'}'
      '${author == null ? '' : ' by ${author!.name}'}';
}

final authors = EntityType<Author>(
  'author',
  id: (author) => author.id,
  revision: (author) => author.version,
);

final articles = EntityType<Article>(
  'article',
  id: (article) => article.id,
  revision: (article) => article.version,
  parts: [
    EntityPart.of(
      authors.one,
      get: (article) => article.author,
      set: (article, author) => article.copyWith(author: author),
    ),
  ],
);

class Harness {
  Harness({CacheStore? store, FakeClock? clock, DataScope scope = alice})
    : clock = clock ?? FakeClock() {
    client = DataClient(
      scope: scope,
      config: ClientConfig(
        clock: this.clock,
        entities: records,
        store: store,
        defaultPolicy: const QueryPolicy(retry: RetryPolicy.none()),
      ),
    );
    addTearDown(() async {
      await client.close();
      await settle();
      expect(records.length, 0);
      expect(this.clock.activeTimers, 0);
    });
  }

  final FakeClock clock;
  final EntityStore records = EntityStore();
  late final DataClient client;

  final FakeSource<List<Article>> lists = FakeSource();

  /// Which list each call of [lists] was for.
  final List<String> listNames = [];
  final FakeSource<Article> details = FakeSource();
  final FakeSource<Object?> writes = FakeSource();

  DataQuery<List<Article>> list(
    String name, {
    ValueCodec<List<Article>>? codec,
  }) => DataQuery(
    key: QueryKey(['list', name]),
    fetcher: (context) {
      listNames.add(name);
      return lists.fetch(context);
    },
    entities: articles.list,
    codec: codec,
  );

  DataQuery<Article> detail(String id) => DataQuery(
    key: QueryKey(['detail', id]),
    fetcher: details.fetch,
    entities: articles.one,
  );

  /// Watches [query] and keeps what it shows.
  List<DataSnapshot<T>> watch<T>(DataQuery<T> query) {
    final seen = <DataSnapshot<T>>[];
    final subscription = client.watch(query).listen(seen.add);
    addTearDown(subscription.cancel);
    return seen;
  }

  /// Sends a write that [writes] answers.
  MutationHandle<Object?> write(
    List<LocalEdit> edits, {
    List<LocalEdit> Function(Object? result)? results,
    String? id,
    List<QueryKey> invalidates = const [],
  }) => client.mutate(
    DataMutation<void, Object?>(
      send: (_, context) => writes.fetch(
        QueryContext(scope: context.scope, cancelSignal: context.cancelSignal),
      ),
      edits: (_) => edits,
      results: results == null ? null : (result, _) => results(result),
      invalidatesKeys: (_) => invalidates,
      retry: const RetryPolicy.none(),
    ),
    null,
    operationId: id,
  );
}

extension Shown<T> on List<DataSnapshot<T>> {
  String get now => '${last.valueOrNull}';
}
