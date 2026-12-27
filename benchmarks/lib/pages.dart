import 'dart:io';

import 'package:headwater/headwater.dart';
import 'package:headwater_entities/headwater_entities.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'report.dart';

typedef Row = ({int id, int rank, String name});

const pageSize = 50;
const maxPages = 10;

const _next = '''
SELECT id, rank, name FROM items
WHERE (rank, id) > (?, ?) ORDER BY rank, id LIMIT ?''';

/// Pages through [count] rows for [pages] pages, and back to the start.
Future<Report> measurePages({required int count, required int pages}) async {
  final report = Report();
  final folder = Directory.systemTemp.createTempSync('headwater_pages');
  final database = sqlite3.open(p.join(folder.path, 'items.db'));
  try {
    database
      ..execute(
        'CREATE TABLE items '
        '(id INTEGER PRIMARY KEY, rank INTEGER NOT NULL, name TEXT NOT NULL)',
      )
      ..execute('''
WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < $count - 1)
INSERT INTO items SELECT i, i * 7919 % 100000, 'Item ' || i FROM n''')
      ..execute('CREATE INDEX items_rank ON items (rank, id)');
    final plan = database
        .select('EXPLAIN QUERY PLAN $_next', [0, 0, pageSize])
        .map((row) => row['detail'])
        .join('; ');
    report
      ..add('rows', count)
      ..add('plan', plan)
      ..check(
        'the index is used, without sorting',
        plan.contains('items_rank') && !plan.contains('TEMP B-TREE'),
      );

    final statement = database.prepare(_next);
    final reads = <int>[];
    final items = EntityType<Row>('item', id: (row) => row.id);
    final records = EntityStore();
    final client = DataClient(config: ClientConfig(entities: records));
    final pager = client.openPages(
      InfiniteDataQuery<Row, String>(
        key: QueryKey(['items']),
        fetchPage: (_, cursor) {
          final [rank, id] = (cursor ?? '-1 -1').split(' ');
          final watch = Stopwatch()..start();
          final rows = [
            for (final row in statement.select([
              int.parse(rank),
              int.parse(id),
              pageSize,
            ]))
              (
                id: row['id'] as int,
                rank: row['rank'] as int,
                name: row['name'] as String,
              ),
          ];
          reads.add(watch.elapsedMicroseconds);
          return DataPage(
            items: rows,
            next: rows.length < pageSize
                ? null
                : '${rows.last.rank} ${rows.last.id}',
          );
        },
        idOf: (row) => row.id,
        maxPages: maxPages,
        entities: items.list,
      ),
    );

    var mostItems = 0, mostRecords = 0, mostPages = 0;
    final steps = <int>[];
    Future<void> move(void Function() load) async {
      final watch = Stopwatch()..start();
      final before = pager.snapshot;
      load();
      await pager.stream.firstWhere(
        (now) =>
            !identical(now.items, before.items) &&
            now.next.status != PageEdgeStatus.loading &&
            now.previous.status != PageEdgeStatus.loading,
      );
      steps.add(watch.elapsedMicroseconds);
      await Future<void>.delayed(Duration.zero);
      final sizes = [
        pager.snapshot.items.length,
        records.length,
        client.stats.queries,
      ];
      if (sizes[0] > mostItems) mostItems = sizes[0];
      if (sizes[1] > mostRecords) mostRecords = sizes[1];
      if (sizes[2] > mostPages) mostPages = sizes[2];
    }

    await pager.stream.firstWhere((now) => now.hasValue);
    final first = pager.snapshot.items.first;
    for (var i = 1; i < pages; i++) {
      await move(pager.loadNext);
    }
    final memory = ProcessInfo.currentRss;
    while (pager.snapshot.previous.status == PageEdgeStatus.ready) {
      await move(pager.loadPrevious);
    }
    report
      ..add('pages scrolled', '$pages and back')
      ..add('items in memory, at most', mostItems)
      ..add('records in memory, at most', mostRecords)
      ..time('SQLite read of one page', reads)
      ..time('whole step to the next page', steps)
      ..add('memory at the far end', '${memory ~/ (1024 * 1024)} MB')
      ..check('at most ${pageSize * maxPages} items', mostItems <= 500)
      ..check('at most ${pageSize * maxPages} records', mostRecords <= 500)
      ..check('at most $maxPages pages', mostPages <= maxPages)
      ..check('back at the first item', pager.snapshot.items.first == first);
    pager.close();
    await client.close();
    statement.close();
  } finally {
    database.close();
    folder.deleteSync(recursive: true);
  }
  return report;
}
