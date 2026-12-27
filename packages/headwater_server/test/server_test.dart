import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:headwater_server/headwater_server.dart';
import 'package:headwater_server/testing.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'support/requests.dart';
import 'support/shop.dart';

/// A server with one user and one operation.
SyncServer<SyncSession, Object?> openNotes({
  FutureOr<void> Function(Json input, DeviceWrite<SyncSession, Object?> write)?
  run,
  SyncStore<Object?>? store,
  String? Function()? access,
  Json? Function(StoredRecord, Json, SyncSession)? view,
  Map<String, ServerOperation<SyncSession, Object?, Object?>> more = const {},
  void Function(Object, StackTrace, String)? onError,
}) => SyncServer(
  store: store ?? MemoryStore(null),
  authenticate: (_) =>
      SyncSession(partition: 'p', principal: 'a', access: access?.call()),
  feeds: {
    'shop': ServerFeed(collections: const {'notes'}, view: view),
    'other': const ServerFeed(collections: {'others'}),
  },
  operations: {
    'note': ServerOperation<SyncSession, Object?, Json>(
      parse: (input, _) => input,
      run: (input, write) async {
        write.put('notes', write.id, input);
        await run?.call(input, write);
      },
    ),
    ...more,
  },
  onError: onError ?? (_, _, _) {},
);

Object? codeOf(Json result) => result['code'] ?? result['status'];

/// Listens to a stream and collects what it says.
(StringBuffer, Future<void>) listenTo(Response response) {
  final text = StringBuffer();
  final done = response.read().transform(utf8.decoder).forEach(text.write);
  return (text, done);
}

final class DownStore extends _Delegate {
  int writes = 0;

  @override
  Future<T> read<T>(String partition, Future<T> Function(StoreReader) work) =>
      Future.error(StateError('Down'));

  @override
  Future<T> write<T>(
    String partition,
    Future<T> Function(StoreWriter<Object?>) work,
  ) {
    writes++;
    return Future.error(StateError('Down'));
  }
}

/// A store whose connection for changes is slow.
final class SlowStore extends _Delegate {
  final Completer<void> ready = Completer();

  @override
  Future<Future<void> Function()> listen(
    void Function(String?, Set<String>?) onChange,
  ) async {
    await ready.future;
    return super.listen(onChange);
  }
}

base class _Delegate implements SyncStore<Object?> {
  final MemoryStore<Object?> inner = MemoryStore(null);

  @override
  Future<T> read<T>(String partition, Future<T> Function(StoreReader) work) =>
      inner.read(partition, work);

  @override
  Future<T> write<T>(
    String partition,
    Future<T> Function(StoreWriter<Object?>) work,
  ) => inner.write(partition, work);

  @override
  Future<Future<void> Function()> listen(
    void Function(String?, Set<String>?) onChange,
  ) => inner.listen(onChange);

  @override
  Future<void> prune({required DateTime changes, required DateTime receipts}) =>
      inner.prune(changes: changes, receipts: receipts);

  @override
  Future<void> resetAfterRestore() => inner.resetAfterRestore();
}

void main() {
  test(
    'requests that are too large are refused before anything happens',
    () async {
      final shop = Shop(MemoryStore<Object?>(null));
      await shop.perform({'do': 'put', 'record': product('1', 100)});
      final many = [for (var i = 0; i < 51; i++) sell('w-$i')];
      final (status, body) = await call(
        shop.sync,
        'push',
        body: jsonEncode({'writes': many}),
      );
      expect(status, 413);
      expect(body, {
        'error': {'code': 'too_large'},
      });
      final long = jsonEncode({
        'writes': [sell('w-1')],
      }).padRight(1024 * 1024 + 1);
      expect((await call(shop.sync, 'push', body: long)).$1, 413);
      // Without a length in the headers.
      final parts = Stream.value(utf8.encode(long));
      expect((await call(shop.sync, 'push', body: parts)).$1, 413);
      expect((await pullAll(shop.sync)).single['revision'], '1');
    },
  );

  test(
    'an edit without a base, or of a field that is not listed, is refused',
    () async {
      final shop = Shop(MemoryStore<Object?>(null));
      await shop.perform({'do': 'put', 'record': product('1', 100)});
      const base = {'collection': 'products', 'id': '1', 'revision': '1'};
      Json edit(String id, Json fields, List<Json> bases, [Object? kind]) =>
          write(id, 'products.edit', {
            'kind': kind ?? 'change',
            'id': '1',
            'fields': fields,
          }, bases: bases);
      final results = await push(shop.sync, [
        edit('w-1', {'price': 1}, []),
        edit('w-2', {'owner': 'me'}, [base]),
        edit('w-3', {'id': '2'}, [base]),
        edit('w-4', {'price': 1}, [base], 'steal'),
        edit('w-5', {'price': 1}, [base], 7),
        edit('w-6', {'price': 1}, [base]),
      ]);
      expect(results.map(codeOf), [
        'invalid_write',
        'invalid_input',
        'invalid_input',
        'invalid_input',
        'invalid_input',
        'applied',
      ]);
    },
  );

  test('a refusal undoes what the write did before', () async {
    final sync = openNotes(run: (_, write) => write.refuse('Not a code!'));
    expect(await push(sync, [write('w', 'note', {})]), [
      {'id': 'w', 'status': 'rejected', 'code': 'rejected'},
    ]);
    expect(await pullAll(sync), isEmpty);
  });

  test(
    'an unexpected error keeps no receipt, and the write works later',
    () async {
      var isBroken = true;
      final errors = <Object>[];
      final sync = openNotes(
        run: (_, _) => isBroken ? throw StateError('Broken') : null,
        onError: (error, _, _) {
          errors.add(error);
          throw StateError('The log is full');
        },
      );
      final one = write('w', 'note', {'a': 1});
      expect(await push(sync, [one, one]), [
        {'id': 'w', 'status': 'retry', 'afterMs': 5000},
        {'id': 'w', 'status': 'retry', 'afterMs': 5000},
      ]);
      expect(errors, hasLength(2));
      isBroken = false;
      expect((await push(sync, [one])).single['status'], 'applied');
    },
  );

  test(
    'if the store is down, reading says so and no write counts as refused',
    () async {
      final store = DownStore();
      final sync = Shop(store).sync;
      final (status, body) = await pull(sync);
      expect(status, 503);
      expect(body, {
        'error': {'code': 'unavailable'},
      });
      final results = await push(sync, [sell('1'), sell('2'), sell('3')]);
      expect(results.map(codeOf), ['retry', 'retry', 'retry']);
      expect(store.writes, 1, reason: 'others must not wait for it');
    },
  );

  test('a store that does not know the outcome is not guessed', () async {
    final sync = openNotes(run: (_, _) => throw const UnknownOutcome('lost'));
    expect(await push(sync, [write('w', 'note', {})]), [
      {'id': 'w', 'status': 'unknown'},
    ]);
  });

  test(
    'a hidden record is removed, and a new role reads everything again',
    () async {
      var access = 'seller';
      final sync = openNotes(
        access: () => access,
        view: (_, value, session) =>
            value['secret'] == true && session.access == 'seller'
            ? null
            : value,
      );
      await sync.change('p', (changes) {
        changes
          ..put('notes', '1', {'text': 'a'})
          ..put('notes', '2', {'text': 'b', 'secret': true});
      });
      final (_, first) = await pull(sync);
      expect((first['records']! as List<Object?>), hasLength(1));
      await sync.change(
        'p',
        (changes) => changes.put('notes', '1', {'secret': true}),
      );
      final (_, second) = await pull(sync, first['cursor']);
      expect(second['records'], [
        {'collection': 'notes', 'id': '1', 'revision': '2', 'removed': true},
      ]);
      access = 'manager';
      expect((await pull(sync, second['cursor'])).$1, 410);
      expect(await pullAll(sync), hasLength(2));
    },
  );

  test('receipts and changes are kept as long as configured', () async {
    var now = DateTime.utc(2026);
    await withClock(Clock(() => now), () async {
      final shop = Shop(MemoryStore<Object?>(null), changeDays: 7);
      await shop.perform({'do': 'put', 'record': product('1', 100)});
      final cursor = (await pull(shop.sync)).$2['cursor'];
      final first = await push(shop.sync, [sell('w')]);
      Future<void> pruneAfter(double days) {
        now = DateTime.utc(2026).add(Duration(hours: (days * 24).round()));
        return shop.sync.prune();
      }

      await pruneAfter(6.9);
      expect((await pull(shop.sync, cursor)).$1, 200);
      await pruneAfter(29.9);
      expect((await pull(shop.sync, cursor)).$1, 410);
      expect(await push(shop.sync, [sell('w')]), first);
      await pruneAfter(30.1);
      expect(await push(shop.sync, [sell('w')]), isNot(first));
    });
  });

  test('a stream ends when access ends, and shows that it is alive', () {
    fakeAsync((async) {
      final shop = Shop(MemoryStore<Object?>(null));
      StringBuffer? text;
      var isDone = false;
      shop.sync.handle(requestOf('subscribe?feed=shop', as: 'ben')).then((it) {
        final (said, done) = listenTo(it!);
        text = said;
        done.then((_) => isDone = true);
      });
      async.flushMicrotasks();
      expect('$text', 'event: ready\ndata: {}\n\n');
      async.elapse(const Duration(seconds: 25));
      expect('$text', endsWith('\n\n:\n\n'));
      expect(isDone, isFalse);
      shop.revoked.add('ben');
      async.elapse(const Duration(seconds: 25));
      expect(isDone, isTrue);
      expect(async.periodicTimerCount, 0);
    });
  });

  test('a device that does not read is let go', () {
    fakeAsync((async) {
      final shop = Shop(MemoryStore<Object?>(null));
      // ignore: cancel_subscriptions, the server ends it
      late StreamSubscription<List<int>> device;
      var isDone = false;
      shop.sync.handle(requestOf('subscribe?feed=shop')).then((it) {
        device = it!.read().listen((_) {}, onDone: () => isDone = true);
      });
      async.flushMicrotasks();
      device.pause();
      async.elapse(const Duration(seconds: 25));
      expect(async.periodicTimerCount, 0);
      device.resume();
      async.flushMicrotasks();
      expect(isDone, isTrue);
    });
  });

  test('a device that leaves is forgotten', () {
    fakeAsync((async) {
      final shop = Shop(MemoryStore<Object?>(null));
      shop.sync.handle(requestOf('subscribe?feed=shop')).then((it) {
        it!.read().listen((_) {}).cancel();
      });
      async.flushMicrotasks();
      expect(async.periodicTimerCount, 0);
      shop.perform({'do': 'put', 'record': product('1', 1)});
      async.flushMicrotasks();
      expect(async.nonPeriodicTimerCount, 0);
    });
  });

  test('a hint goes only to those who can read what changed', () async {
    final sync = openNotes();
    final (text, done) = listenTo(
      (await sync.handle(requestOf('subscribe?feed=shop')))!,
    );
    await pumpEventQueue();
    await sync.change('q', (changes) => changes.put('notes', '1', {}));
    await sync.change('p', (changes) => changes.put('others', '1', {}));
    await pumpEventQueue();
    expect('$text', 'event: ready\ndata: {}\n\n');
    await sync.change('p', (changes) => changes.put('notes', '1', {}));
    await sync.close();
    await done;
    expect('$text', endsWith('event: changed\ndata: {"feeds":["shop"]}\n\n'));
  });

  test('many changes at once become few hints', () {
    fakeAsync((async) {
      final shop = Shop(
        MemoryStore<Object?>(null),
        hintInterval: const Duration(seconds: 1),
      );
      StringBuffer? text;
      shop.sync
          .handle(requestOf('subscribe?feed=shop'))
          .then((it) => text = listenTo(it!).$1);
      async.flushMicrotasks();
      for (var i = 0; i < 100; i++) {
        shop.perform({'do': 'put', 'record': product('1', i)});
      }
      async.elapse(const Duration(seconds: 5));
      expect('changed'.allMatches('$text'), hasLength(2));
      shop.sync.close();
      async.flushMicrotasks();
    });
  });

  test('a stream is ready only when no change can be missed', () async {
    final store = SlowStore();
    final sync = Shop(store).sync;
    var isOpen = false;
    final opening = sync
        .handle(requestOf('subscribe?feed=shop'))
        .then((_) => isOpen = true);
    await pumpEventQueue();
    expect(isOpen, isFalse);
    store.ready.complete();
    await opening;
    await sync.close();
    expect(
      (await sync.handle(requestOf('subscribe?feed=shop')))!.statusCode,
      503,
    );
  });

  test('it works alone, as middleware and mounted', () async {
    final sync = openNotes();
    final request = requestOf('capabilities');
    final other = Request('GET', Uri.parse('http://test/other'));
    expect((await sync.handler(request)).statusCode, 200);
    expect((await sync.handler(other)).statusCode, 404);
    final behind = sync.middleware((_) => Response(418));
    expect((await behind(request)).statusCode, 200);
    expect((await behind(other)).statusCode, 418);
    final mounted = await sync.handler(request.change(path: 'sync'));
    expect(mounted.statusCode, 200);
  });

  test('mistakes in the setup are found at the start', () {
    SyncServer<SyncSession, Object?> open({
      int receiptDays = 30,
      int maxBytes = 1024 * 1024,
      Map<String, ServerFeed> feeds = const {},
    }) => SyncServer(
      store: MemoryStore(null),
      authenticate: (_) => null,
      feeds: feeds,
      operations: const {},
      receiptDays: receiptDays,
      maxBytes: maxBytes,
    );
    expect(open(), isNotNull);
    expect(() => open(receiptDays: 29), throwsArgumentError);
    expect(() => open(maxBytes: 1000), throwsArgumentError);
    const feed = ServerFeed(collections: {'x'});
    expect(() => open(feeds: {'a': feed, 'b': feed}), throwsArgumentError);
  });

  test('a collection that no feed has cannot be changed', () {
    expect(
      openNotes().change('p', (changes) => changes.put('nots', '1', {})),
      throwsArgumentError,
    );
  });

  test('a record that was read or saved does not change by accident', () async {
    final sync = openNotes();
    final value = <String, Object?>{'list': <Object?>[]};
    await sync.change('p', (changes) async {
      changes.put('notes', '1', value);
      (value['list']! as List<Object?>).add('late');
      ((await changes.get('notes', '1'))!['list']! as List<Object?>).add('x');
    });
    expect((await pullAll(sync)).single['value'], {'list': <Object?>[]});
  });

  test('removing what does not exist is not a change', () async {
    final sync = openNotes();
    await sync.change('p', (changes) => changes.put('notes', '1', {}));
    await sync.change('p', (changes) => changes.remove('notes', '1'));
    final (_, page) = await pull(sync);
    await sync.change('p', (changes) {
      changes
        ..remove('notes', '1')
        ..remove('notes', '2');
    });
    expect((await pull(sync, page['cursor'])).$2['records'], isEmpty);
  });

  test(
    'a cursor from a state that the server does not have is refused',
    () async {
      final sync = openNotes();
      final (_, page) = await pull(sync);
      final text = page['cursor']! as String;
      final json = utf8.decode(base64Url.decode(base64Url.normalize(text)));
      final [owner, position] = jsonDecode(json) as List<Object?>;
      String cursorAt(int position) => base64Url
          .encode(utf8.encode(jsonEncode([owner, position])))
          .replaceAll('=', '');
      expect((await pull(sync, cursorAt(position! as int))).$1, 200);
      expect((await pull(sync, '${cursorAt(position as int)}x')).$1, 410);
      expect((await pull(sync, cursorAt(position + 1))).$1, 410);
    },
  );

  test('recordEdits checks a record before it is saved', () async {
    final sync = openNotes(
      more: {
        'edit': recordEdits(
          collection: 'notes',
          fields: {'text'},
          check: (value, before, write) {
            if (value['text'] == '') write.refuse('empty');
            return {...value, 'edits': (before?['edits'] as int? ?? 0) + 1};
          },
        ),
      },
    );
    Json edit(String id, String kind, String text, String? revision) => write(
      id,
      'edit',
      {
        'kind': kind,
        'id': 'n',
        'fields': {'text': text},
      },
      bases: [
        {'collection': 'notes', 'id': 'n', 'revision': revision},
      ],
    );
    final results = await push(sync, [
      edit('1', 'create', 'a', null),
      edit('2', 'change', '', '1'),
      edit('3', 'change', 'b', '1'),
    ]);
    expect(results.map(codeOf), ['applied', 'empty', 'applied']);
    expect((await pullAll(sync)).single['value'], {
      'id': 'n',
      'text': 'b',
      'edits': 2,
    });
  });
}
