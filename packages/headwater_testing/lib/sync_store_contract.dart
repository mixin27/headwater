/// A test suite that every `DurableSyncStore` for headwater should pass.
library;

import 'dart:async';
import 'dart:math';

import 'package:headwater_core/headwater_core.dart';
import 'package:test/test.dart';

import 'src/memory_sync_store.dart';

/// Defines the suite. Call it from `main` in a test file.
///
/// [open] must return an empty store. Close what it uses with `addTearDown`.
void testSyncStore(FutureOr<DurableSyncStore> Function() open) {
  group('sync store', () {
    const alice = DataScope(tenant: 't', principal: 'alice');
    const bob = DataScope(tenant: 't', principal: 'bob');
    const ref = RecordRef('products', "it's မြန်မာ");
    final time = DateTime.utc(2026, 1, 2, 3, 4, 5, 6, 7);
    late DurableSyncStore store;
    setUp(() async => store = await open());

    StoredEntry entry(
      String id,
      int sequence, {
      OutboxStatus status = OutboxStatus.waiting,
      Set<RecordRef>? records,
      bool inOrder = true,
      bool shows = true,
      Set<String> after = const {},
      DateTime? nextTryAt,
      DateTime? leaseUntil,
      DateTime? changedAt,
    }) => StoredEntry(
      id: id,
      sequence: sequence,
      status: status,
      records: records ?? {ref},
      createdAt: time,
      changedAt: changedAt ?? time,
      body: '{}',
      inOrder: inOrder,
      shows: shows,
      after: after,
      nextTryAt: nextTryAt,
      leaseUntil: leaseUntil,
    );
    Future<void> put(List<StoredEntry> entries) => store.write((writer) async {
      for (final entry in entries) {
        await writer.putEntry(alice, entry);
      }
    });
    Future<List<String>> ready({
      DurableSyncStore? from,
      DateTime? now,
      int limit = 100,
    }) async => [
      for (final entry in await (from ?? store).read(
        (reader) => reader.ready(
          alice,
          now: now ?? time,
          latest: (now ?? time).add(const Duration(minutes: 5)),
          limit: limit,
        ),
      ))
        entry.id,
    ];

    test('returns every field that was saved', () async {
      await store.write((writer) async {
        await writer.putRecord(
          alice,
          const StoredRecord(
            ref,
            accepted: '{"a":"\u0000 \'"}',
            revision: 9007199254740991,
            shown: '{"a":"ကော်ဖီ"}',
            isPending: true,
          ),
        );
        await writer.putEntry(alice, entry('other', 1));
        await writer.putEntry(
          alice,
          StoredEntry(
            id: 'e',
            sequence: 2,
            status: OutboxStatus.sending,
            records: {ref, const RecordRef('sales', '1')},
            createdAt: time,
            changedAt: time.add(const Duration(microseconds: 1)),
            body: '{"b":"\'ကော်ဖီ\'"}',
            shows: false,
            inOrder: false,
            after: const {'other'},
            nextTryAt: time.add(const Duration(seconds: 2)),
            lease: 'me',
            leaseUntil: time.add(const Duration(seconds: 3)),
          ),
        );
        await writer.putCheckpoint(
          alice,
          'feed',
          StoredCheckpoint(
            version: 3,
            cursor: 'c',
            isRebuilding: true,
            pulledAt: time,
          ),
        );
        await writer.putAssignedId(alice, ref, '42');
      });
      await store.read((reader) async {
        final record = (await reader.record(alice, ref))!;
        expect(record.ref, ref);
        expect(record.accepted, '{"a":"\u0000 \'"}');
        expect(record.revision, 9007199254740991);
        expect(record.shown, '{"a":"ကော်ဖီ"}');
        expect(record.isPending, isTrue);
        final saved = (await reader.entry(alice, 'e'))!;
        expect(saved.sequence, 2);
        expect(saved.status, OutboxStatus.sending);
        expect(saved.records, {ref, const RecordRef('sales', '1')});
        expect(saved.createdAt, time);
        expect(saved.changedAt, time.add(const Duration(microseconds: 1)));
        expect(saved.body, '{"b":"\'ကော်ဖီ\'"}');
        expect([saved.shows, saved.inOrder], [false, false]);
        expect(saved.after, {'other'});
        expect(saved.nextTryAt, time.add(const Duration(seconds: 2)));
        expect(saved.lease, 'me');
        expect(saved.leaseUntil, time.add(const Duration(seconds: 3)));
        final checkpoint = (await reader.checkpoint(alice, 'feed'))!;
        expect(checkpoint.version, 3);
        expect(checkpoint.cursor, 'c');
        expect(checkpoint.isRebuilding, isTrue);
        expect(checkpoint.pulledAt, time);
        expect(await reader.assignedId(alice, ref), '42');
        expect(await reader.lastSequence(alice), 2);
        expect(await reader.lastSequence(bob), 0);
      });
    });

    test('empty fields stay empty', () async {
      await store.write((writer) async {
        await writer.putRecord(alice, const StoredRecord(ref));
        await writer.putEntry(alice, entry('e', 1, records: const {}));
        await writer.putCheckpoint(
          alice,
          'feed',
          const StoredCheckpoint(version: 1),
        );
      });
      await store.read((reader) async {
        final record = (await reader.record(alice, ref))!;
        expect(
          [record.accepted, record.revision, record.shown],
          [null, null, null],
        );
        final saved = (await reader.entry(alice, 'e'))!;
        expect(
          [saved.nextTryAt, saved.lease, saved.leaseUntil],
          [null, null, null],
        );
        expect(saved.records, isEmpty);
        expect(saved.after, isEmpty);
        final checkpoint = (await reader.checkpoint(alice, 'feed'))!;
        expect([checkpoint.cursor, checkpoint.pulledAt], [null, null]);
        expect(await reader.checkpoint(alice, 'other'), isNull);
      });
    });

    test('a write that fails changes nothing', () async {
      await put([entry('kept', 1)]);
      await expectLater(
        store.write((writer) async {
          await writer.putEntry(alice, entry('new', 2));
          await writer.removeFinished(alice, time);
          await writer.clear(alice);
          throw const FormatException('stop');
        }),
        throwsFormatException,
      );
      final entries = await store.read((reader) => reader.entries(alice));
      expect(entries.map((entry) => entry.id), ['kept']);
    });

    test('writes run one after another', () async {
      await Future.wait([
        for (var i = 0; i < 20; i++)
          store.write((writer) async {
            final last = await writer.lastSequence(alice);
            await Future<void>.delayed(Duration.zero);
            await writer.putEntry(alice, entry('$i', last + 1));
          }),
      ]);
      expect(await store.read((reader) => reader.lastSequence(alice)), 20);
    });

    test('scopes are separate', () async {
      await store.write((writer) async {
        await writer.putRecord(alice, const StoredRecord(ref, shown: '{}'));
        await writer.putEntry(alice, entry('e', 1));
        await writer.putCheckpoint(
          alice,
          'feed',
          const StoredCheckpoint(version: 1),
        );
        await writer.stage(alice, 'feed', const StoredRecord(ref));
        await writer.putAssignedId(alice, ref, '1');
        await writer.putRecord(bob, const StoredRecord(ref, shown: '{"b":1}'));
      });
      Future<List<Object?>> all(DataScope scope) => store.read(
        (reader) async => [
          (await reader.record(scope, ref))?.shown,
          (await reader.records(scope, 'products')).length,
          (await reader.entry(scope, 'e'))?.id,
          (await reader.entries(scope)).length,
          (await reader.entriesOn(scope, ref)).length,
          (await reader.counts(scope)).length,
          (await reader.checkpoint(scope, 'feed'))?.version,
          (await reader.staged(scope, 'feed')).length,
          await reader.assignedId(scope, ref),
        ],
      );
      final others = ['{"b":1}', 1, null, 0, 0, 0, null, 0, null];
      expect(await all(alice), ['{}', 1, 'e', 1, 1, 1, 1, 1, '1']);
      expect(await all(bob), others);
      await store.write((writer) => writer.clear(alice));
      expect(await all(alice), [null, 0, null, 0, 0, 0, null, 0, null]);
      expect(await all(bob), others);
    });

    test('finds writes', () async {
      const other = RecordRef('products', 'other');
      await put([
        entry('c', 3, after: {'a', 'b'}),
        entry('a', 1, status: OutboxStatus.confirmed),
        entry('b', 2, records: {other}, status: OutboxStatus.rejected),
        entry('d', 4, shows: false, status: OutboxStatus.confirmed),
      ]);
      Future<List<String>> ids(
        Future<List<StoredEntry>> Function(SyncReader reader) find,
      ) async => [for (final entry in await store.read(find)) entry.id];
      expect(await ids((r) => r.entries(alice)), ['a', 'b', 'c', 'd']);
      expect(
        await ids(
          (r) => r.entries(
            alice,
            statuses: {OutboxStatus.confirmed, OutboxStatus.waiting},
          ),
        ),
        ['a', 'c', 'd'],
      );
      expect(
        await ids(
          (r) =>
              r.entries(alice, statuses: {OutboxStatus.confirmed}, shows: true),
        ),
        ['a'],
      );
      expect(await ids((r) => r.entriesOn(alice, ref)), ['a', 'c']);
      expect(await ids((r) => r.entriesAfter(alice, 'b')), ['c']);
      expect(await store.read((r) => r.counts(alice)), {
        OutboxStatus.confirmed: 2,
        OutboxStatus.waiting: 1,
        OutboxStatus.rejected: 1,
      });
      // Replacing a write also replaces what it refers to.
      await put([
        entry('c', 3, records: {other}, after: {'a'}),
      ]);
      expect(await ids((r) => r.entriesOn(alice, ref)), ['a']);
      expect(await ids((r) => r.entriesOn(alice, other)), ['b', 'c']);
      expect(await ids((r) => r.entriesAfter(alice, 'b')), isEmpty);
    });

    test('removes only finished writes', () async {
      final old = time.subtract(const Duration(days: 1));
      await put([
        for (final (i, status) in OutboxStatus.values.indexed) ...[
          entry(
            '${status.name} old',
            i,
            status: status,
            shows: false,
            changedAt: old,
          ),
          entry('${status.name} new', i + 100, status: status, shows: false),
        ],
        entry('shown', 50, status: OutboxStatus.confirmed, changedAt: old),
      ]);
      await store.write((writer) => writer.removeFinished(alice, time));
      final entries = await store.read((reader) => reader.entries(alice));
      expect(
        entries.map((entry) => entry.id).where((id) => !id.endsWith('new')),
        [
          'waiting old',
          'sending old',
          'conflict old',
          'uncertain old',
          'rejected old',
          'shown',
        ],
      );
      expect(entries.where((entry) => entry.id.endsWith('new')), hasLength(8));
    });

    test('collects a new copy', () async {
      const other = RecordRef('sales', '1');
      await store.write((writer) async {
        await writer.stage(
          alice,
          'feed',
          const StoredRecord(ref, accepted: '{"a":1}', revision: 1),
        );
        await writer.stage(
          alice,
          'feed',
          const StoredRecord(ref, accepted: '{"a":2}', revision: 2),
        );
        // An old answer that comes late.
        await writer.stage(
          alice,
          'feed',
          const StoredRecord(ref, accepted: '{"a":1}', revision: 1),
        );
        await writer.stage(
          alice,
          'feed',
          const StoredRecord(other, accepted: '{}'),
        );
        await writer.stage(alice, 'feed', const StoredRecord(other));
        await writer.stage(alice, 'other', const StoredRecord(ref));
      });
      final staged = await store.read((reader) => reader.staged(alice, 'feed'));
      expect([
        for (final record in staged) (record.ref, record.accepted),
      ], unorderedEquals([(ref, '{"a":2}'), (other, null)]));
      await store.write((writer) => writer.clearStaged(alice, 'feed'));
      await store.read((reader) async {
        expect(await reader.staged(alice, 'feed'), isEmpty);
        expect(await reader.staged(alice, 'other'), hasLength(1));
        expect(await reader.records(alice, 'products'), isEmpty);
      });
    });

    test('knows when something can be done', () async {
      DateTime at(int seconds) => time.add(Duration(seconds: seconds));
      await put([
        entry('a', 1, nextTryAt: at(5)),
        entry('b', 2, nextTryAt: at(-5)),
        entry('c', 3, status: OutboxStatus.sending, leaseUntil: at(3)),
        entry('d', 4, status: OutboxStatus.uncertain, nextTryAt: at(1)),
      ]);
      Future<DateTime?> next(DateTime now) =>
          store.read((reader) => reader.nextTime(alice, now));
      expect(await next(time), at(3));
      expect(await next(at(3)), at(5));
      expect(await next(at(5)), isNull);
    });

    test('a far time to try again means that the clock changed', () async {
      await put([
        entry(
          'soon',
          1,
          records: {},
          nextTryAt: time.add(const Duration(minutes: 5)),
        ),
        entry(
          'far',
          2,
          records: {},
          nextTryAt: time.add(const Duration(days: 1)),
        ),
      ]);
      expect(await ready(), ['far']);
    });

    test('chooses the same writes to send as the reference', () async {
      final random = Random(6);
      const statuses = OutboxStatus.values;
      for (var run = 0; run < 60; run++) {
        final reference = MemorySyncStore();
        final known = [for (var i = 0; i < 8; i++) random.nextInt(4)];
        final entries = [
          for (var i = 0; i < 12; i++)
            entry(
              '$run-$i',
              // Now and then one takes the place of another.
              i ~/ (random.nextInt(8) == 0 ? 2 : 1),
              status: random.nextInt(3) > 0
                  ? OutboxStatus.waiting
                  : statuses[random.nextInt(statuses.length)],
              records: {
                for (var n = random.nextInt(3); n > 0; n--)
                  RecordRef('c', '${random.nextInt(8)}'),
              },
              inOrder: random.nextBool(),
              after: {
                if (i > 0 && random.nextInt(4) == 0)
                  '$run-${random.nextInt(i)}',
              },
              nextTryAt: random.nextInt(4) == 0
                  ? time.add(Duration(seconds: random.nextInt(5) - 2))
                  : null,
            ),
        ];
        for (final target in [store, reference]) {
          await target.write((writer) async {
            await writer.clear(alice);
            for (final (i, accepted) in known.indexed) {
              if (accepted == 0) continue;
              await writer.putRecord(
                alice,
                StoredRecord(
                  RecordRef('c', '$i'),
                  accepted: accepted == 1 ? null : '{}',
                  shown: '{}',
                ),
              );
            }
            for (final entry in entries) {
              await writer.putEntry(alice, entry);
            }
          });
        }
        final expected = await ready(from: reference);
        expect((await ready()).toSet(), expected.toSet(), reason: 'run $run');
        expect(await ready(limit: 1), hasLength(min(1, expected.length)));
      }
    });
  });
}
