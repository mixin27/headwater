import 'dart:async';

import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late ShopServer server;
  setUp(() => server = ShopServer()..put(const Product('a', stock: 10)));

  group('an answer that got lost', () {
    test('leads to a repeat with the same ID and one effect', () async {
      final device = Device(server);
      await settleAll();
      server.afterSend = () => throw ShopServer.interrupted;
      final entry = await device.sync.add(sell, const Sale('s1', 'a', 2));
      await settleAll();
      final sent = (await device.sync.entry(entry.id))!;
      expect(sent.status, OutboxStatus.waiting);
      expect(sent.attempts, 1);
      expect(await device.stock('a'), 8);
      server.afterSend = null;
      await device.crash(downtime: const Duration(minutes: 1));
      expect(server.received, [entry.id, entry.id]);
      expect(server.applied, [entry.id]);
      expect(server.product('a')!.stock, 8);
      expect(await device.stock('a'), 8);
      expect((await device.sync.status()).isDone, isTrue);
    });

    test('is uncertain if the server cannot recognize a repeat', () async {
      server = ShopServer(hasReceipts: false, namesWrites: false)
        ..put(const Product('a', stock: 10));
      final device = Device(server, feeds: const []);
      server.afterSend = () => throw ShopServer.interrupted;
      final entry = await device.sync.add(sell, const Sale('s1', 'a', 2));
      await settleAll();
      server.afterSend = null;
      await device.crash(downtime: const Duration(hours: 1));
      expect(server.received, [entry.id], reason: 'never sent twice');
      final saved = (await device.sync.entry(entry.id))!;
      expect(saved.status, OutboxStatus.uncertain);
      expect(saved.failureCode, 'interrupted');
      expect((await device.sync.status()).needsAttention, 1);

      await device.sync.settle(entry.id, applied: true);
      await settleAll();
      expect(server.received, hasLength(1));
      expect((await device.sync.status()).isDone, isTrue);
    });

    test('is sent again when somebody says that it never arrived', () async {
      server = ShopServer(hasReceipts: false)
        ..put(const Product('a', stock: 10));
      final device = Device(server);
      await settleAll();
      server.beforeSend = () => throw ShopServer.interrupted;
      final entry = await device.sync.add(sell, const Sale('s1', 'a', 2));
      await settleAll();
      server.beforeSend = null;
      await device.sync.settle(entry.id, applied: false);
      await device.advance(const Duration(minutes: 3));
      expect(server.applied, [entry.id]);
      expect(await device.stock('a'), 8);
    });

    test('is looked up if the server can tell', () async {
      server = ShopServer(hasReceipts: false)
        ..put(const Product('a', stock: 10));
      final device = Device(server, backend: server.backend(looksUp: true));
      await settleAll();
      server.afterSend = () => throw ShopServer.interrupted;
      final arrived = await device.sync.add(sell, const Sale('s1', 'a', 2));
      await settleAll();
      server
        ..afterSend = null
        ..beforeSend = () => throw ShopServer.interrupted;
      final lost = await device.sync.add(sell, const Sale('s2', 'a', 3));
      await settleAll();
      server.beforeSend = null;
      await device.sync.syncNow();
      await device.advance(const Duration(minutes: 3));
      expect(server.received, [arrived.id, lost.id]);
      expect(server.product('a')!.stock, 5);
      expect(await device.stock('a'), 5);
      expect((await device.sync.status()).isDone, isTrue);
    });

    test('does not count as a failure of the server', () async {
      final device = Device(server);
      await settleAll();
      server.beforeSend = () => throw ShopServer.interrupted;
      final entry = await device.sync.add(sell, const Sale('s1', 'a', 2));
      await settleAll();
      for (var i = 0; i < 10; i++) {
        await device.advance(const Duration(minutes: 3));
      }
      expect((await device.sync.entry(entry.id))!.attempts, greaterThan(5));

      // The server now fails four times, which is less than `maxAttempts`.
      var failures = 0;
      server.beforeSend = () {
        if (failures == 4) return;
        failures++;
        throw StateError('Something nobody expected');
      };
      for (var i = 0; i < 5; i++) {
        await device.advance(const Duration(minutes: 3));
      }
      expect(failures, 4);
      expect(server.applied, [entry.id]);
      expect(await device.stock('a'), 8);
      expect((await device.sync.status()).isDone, isTrue);
    });

    test('ends as uncertain if the server fails five times', () async {
      final device = Device(server);
      await settleAll();
      server.beforeSend = () => throw ShopServer.interrupted;
      final entry = await device.sync.add(sell, const Sale('s1', 'a', 2));
      await settleAll();
      var failures = 0;
      server.beforeSend = () {
        failures++;
        throw StateError('Something nobody expected');
      };
      for (var i = 0; i < 4; i++) {
        await device.advance(const Duration(minutes: 3));
      }
      // The count is saved with the write.
      await device.crash(downtime: const Duration(minutes: 3));
      for (var i = 0; i < 4; i++) {
        await device.advance(const Duration(minutes: 3));
      }
      expect(failures, 5);
      expect(
        (await device.sync.entry(entry.id))!.status,
        OutboxStatus.uncertain,
      );

      // Sending it again starts from zero, so one more problem changes nothing.
      server.beforeSend = () => throw ShopServer.interrupted;
      await device.sync.settle(entry.id, applied: false);
      await settleAll();
      server.beforeSend = null;
      await device.advance(const Duration(minutes: 3));
      expect(server.applied, [entry.id]);
      expect((await device.sync.status()).isDone, isTrue);
    });

    test('is uncertain once the server may have forgotten it', () async {
      final device = Device(
        server,
        feeds: const [],
        backend: server.backend(remembersFor: const Duration(hours: 1)),
      );
      server.beforeSend = () => throw ShopServer.interrupted;
      final entry = await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      await device.crash(downtime: const Duration(minutes: 59, seconds: 40));
      expect(
        (await device.sync.entry(entry.id))!.status,
        OutboxStatus.uncertain,
      );
    });

    test('days without a connection do not count for that', () async {
      final device = Device(
        server,
        backend: server.backend(remembersFor: const Duration(hours: 1)),
      );
      server.beforeSend = () => throw ShopServer.offline;
      final entry = await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      server.beforeSend = null;
      await device.crash(downtime: const Duration(days: 5));
      expect(server.applied, [entry.id]);
    });

    test('the time for repeats starts when it is really sent', () async {
      final device = Device(
        server,
        feeds: const [],
        backend: server.backend(remembersFor: const Duration(hours: 1)),
      );
      server.beforeSend = () => throw ShopServer.offline;
      final entry = await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      server.beforeSend = () => throw ShopServer.interrupted;
      await device.crash(downtime: const Duration(days: 5));
      expect((await device.sync.entry(entry.id))!.status, OutboxStatus.waiting);
      server.beforeSend = null;
      await device.sync.syncNow();
      expect(server.applied, [entry.id]);
    });
  });

  group('a crash', () {
    test('while sending leads to a repeat after the lease', () async {
      server = ShopServer(namesWrites: false)
        ..put(const Product('a', stock: 10));
      final device = Device(server);
      await settleAll();
      final answer = Completer<void>();
      var hangs = true;
      device.backend = SyncBackend(
        send: (entry, _) async {
          final result = server.handle(entry);
          if (hangs) await answer.future;
          return result;
        },
        pull: server.pull,
        remembersFor: const Duration(days: 1),
      );
      await device.crash();
      final entry = await device.sync.add(sell, const Sale('s1', 'a', 4));
      await settleAll();
      expect((await device.sync.entry(entry.id))!.status, OutboxStatus.sending);
      hangs = false;
      await device.crash();
      // Another process could still be sending it.
      expect(server.received, [entry.id]);
      await device.advance(const Duration(seconds: 46));
      expect(server.received, [entry.id, entry.id]);
      expect(server.applied, [entry.id]);
      expect(await device.stock('a'), 6);
      expect((await device.sync.status()).isDone, isTrue);
    });

    test('while sending needs no repeat if the changes name it', () async {
      final device = Device(server);
      await settleAll();
      var isGone = false;
      device.backend = SyncBackend(
        send: (entry, _) async {
          server.handle(entry);
          isGone = true;
          return Completer<SendResult>().future;
        },
        pull: server.pull,
      );
      await device.crash();
      final entry = await device.sync.add(sell, const Sale('s1', 'a', 4));
      await settleAll();
      expect(isGone, isTrue);
      await device.crash();
      expect(await device.stock('a'), 6, reason: 'not taken off twice');
      await device.advance(const Duration(seconds: 46));
      expect(server.received, [entry.id]);
      expect((await device.sync.status()).isDone, isTrue);
    });

    test('closing does not leave writes waiting for a lease', () async {
      final device = Device(server);
      await settleAll();
      final answer = Completer<void>();
      device.backend = SyncBackend(
        send: (entry, _) async {
          server.handle(entry);
          await answer.future;
          return const SendAccepted();
        },
        remembersFor: const Duration(days: 1),
        pull: server.pull,
      );
      await device.crash();
      final entry = await device.sync.add(sell, const Sale('s1', 'a', 4));
      await settleAll();
      await device.sync.close();
      device
        ..backend = server.backend()
        ..start();
      await settleAll();
      expect(server.received, [entry.id, entry.id]);
      expect(server.applied, [entry.id]);
    });

    test('an old worker cannot save after its lease was taken over', () async {
      final device = Device(server);
      await settleAll();
      final answer = Completer<SendResult>();
      final secondAnswer = Completer<SendResult>();
      var calls = 0;
      SyncBackend backend() => SyncBackend(
        send: (entry, _) => ++calls == 1 ? answer.future : secondAnswer.future,
        remembersFor: const Duration(days: 1),
      );
      SyncEngine worker(DataClient client) => SyncEngine(
        client,
        store: device.store,
        backend: backend(),
        collections: [products, sales],
        operations: [sell],
      );
      await device.sync.close();
      final old = worker(device.client);
      final entry = await old.add(sell, const Sale('s1', 'a', 4));
      await settleAll();
      expect(calls, 1);

      // The first process sleeps, and a second one comes.
      final later = FakeClock(
        start: device.clock.nowUtc().add(const Duration(minutes: 2)),
      );
      final client = DataClient(
        scope: alice,
        config: ClientConfig(clock: later),
      );
      final other = worker(client);
      await settleAll();
      later.advance(const Duration(seconds: 5));
      await settleAll();
      expect(calls, 2);

      answer.complete(const SendRefused('sold_out'));
      await settleAll();
      expect((await other.entry(entry.id))!.status, OutboxStatus.sending);
      secondAnswer.complete(const SendAccepted());
      await settleAll();
      final saved = (await other.entry(entry.id))!;
      expect(saved.status, OutboxStatus.confirmed);
      expect(saved.failureCode, isNull);
      await old.close();
      await other.close();
      await client.close();
    });

    test('two workers never send one write at the same time', () async {
      server.put(const Product('a', stock: 1000));
      final device = Device(server);
      await settleAll();
      var running = 0;
      var most = 0;
      final sent = <String>[];
      final backend = SyncBackend(
        send: (entry, _) async {
          expect(++running, lessThanOrEqualTo(2));
          if (running > most) most = running;
          sent.add(entry.id);
          await settle();
          running--;
          return server.handle(entry);
        },
      );
      await device.sync.close();
      final workers = [
        for (var i = 0; i < 2; i++)
          SyncEngine(
            device.client,
            store: device.store,
            backend: backend,
            collections: [products, sales],
            operations: [sell],
            policy: const SyncPolicy(maxRequests: 1),
          ),
      ];
      for (var i = 0; i < 20; i++) {
        await workers[i % 2].add(sell, Sale('s$i', 'p$i'));
      }
      await settleAll();
      await workers[1].syncNow();
      await workers[0].syncNow();
      expect(sent, hasLength(20));
      expect(sent.toSet(), hasLength(20));
      for (final worker in workers) {
        await worker.close();
      }
    });
  });

  group('without a connection', () {
    test('waits longer and longer, but not when asked', () async {
      final device = Device(server);
      await settleAll();
      var tries = 0;
      server.beforeSend = () {
        tries++;
        throw ShopServer.offline;
      };
      await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      expect(tries, 1);
      for (var i = 0; i < 3600; i += 10) {
        await device.advance(const Duration(seconds: 10));
      }
      expect(tries, inInclusiveRange(25, 70));
      final entry = (await device.sync.outbox()).single;
      expect(entry.status, OutboxStatus.waiting);
      expect(entry.attempts, 0, reason: 'nothing was sent');
      final before = tries;
      final status = await device.sync.syncNow();
      expect(tries, before + 1);
      expect(status.failure, isA<TransportFailure>());
      expect(status.unsent, 1);
      expect(status.oldestAt, entry.createdAt);
      device.client.revalidate();
      await device.advance(const Duration(seconds: 5));
      expect(tries, before + 2);
      server.beforeSend = null;
      expect((await device.sync.syncNow()).failure, isNull);
    });

    test('asking sends again what was cut off, but not what failed', () async {
      server = ShopServer(namesWrites: false)
        ..put(const Product('a', stock: 10));
      server.put(const Product('b', stock: 5));
      final device = Device(server);
      await settleAll();
      server.afterSend = () => throw ShopServer.interrupted;
      for (var i = 0; i < 6; i++) {
        if (i == 0) await device.sync.add(sell, const Sale('s1', 'a'));
        await device.sync.syncNow();
      }
      expect(server.received.length, greaterThan(5), reason: 'no limit');
      expect((await device.sync.outbox()).single.status, OutboxStatus.waiting);
      server.afterSend = null;
      expect((await device.sync.syncNow()).isDone, isTrue);

      server
        ..received.clear()
        ..afterSend = () => throw const TransportFailure(
          TransportProblem.server,
          statusCode: 500,
        );
      await device.sync.add(sell, const Sale('s2', 'b'));
      for (var i = 0; i < 6; i++) {
        await device.sync.syncNow();
      }
      expect(server.received, hasLength(1));
    });

    test('respects how long the server wants to be left alone', () async {
      final device = Device(server);
      await settleAll();
      var tries = 0;
      server.beforeSend = () {
        tries++;
        throw const TransportFailure(
          TransportProblem.rateLimited,
          retryAfter: Duration(minutes: 10),
        );
      };
      await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      await device.advance(const Duration(minutes: 9));
      expect(tries, 1);
      await device.advance(const Duration(minutes: 2));
      expect(tries, 2);
    });

    group('that the adapter reports for each write', () {
      DataFailure? problem;
      late Set<String> reached;
      setUp(() {
        problem = ShopServer.offline;
        reached = {};
      });

      SyncBackend adapter({int maxBatch = 1}) => SyncBackend.batched(
        maxBatch: maxBatch,
        sendAll: (entries, _) async => {
          for (final entry in entries)
            entry.id: switch (problem) {
              final SourceFailure failure when !reached.contains(entry.id) =>
                SendFailed(failure),
              _ => server.handle(entry),
            },
        },
        pull: server.pull,
        remembersFor: const Duration(days: 1),
      );

      Future<void> addThree(Device device) async {
        for (var i = 1; i < 4; i++) {
          await device.sync.add(sell, Sale('s$i', 'a'), id: '$i');
          await device.advance(const Duration(seconds: 7));
        }
      }

      test('sends all of them once it is back', () async {
        final device = Device(server, backend: adapter());
        await settleAll();
        await addThree(device);
        await device.advance(const Duration(minutes: 10));
        for (final entry in await device.sync.outbox()) {
          expect(entry.status, OutboxStatus.waiting);
          expect(entry.attempts, 0, reason: 'nothing was sent');
        }
        expect((await device.sync.status()).failure, isA<TransportFailure>());
        problem = null;
        while (server.applied.isEmpty) {
          await device.advance(const Duration(milliseconds: 100));
        }
        expect(server.applied, ['1', '2', '3']);
        expect((await device.sync.status()).isDone, isTrue);
      });

      test('sends the rest if it was lost in the middle', () async {
        final device = Device(server, backend: adapter(maxBatch: 8));
        await settleAll();
        await addThree(device);
        reached = {'1'};
        await device.sync.syncNow();
        expect(server.applied, ['1']);
        expect((await device.sync.entry('2'))!.attempts, 0);
        problem = null;
        await device.sync.syncNow();
        expect(server.applied, ['1', '2', '3']);
      });

      test('asks for a new sign-in and goes on', () async {
        var renewals = 0;
        final device = Device(
          server,
          backend: adapter(maxBatch: 8),
          onUnauthenticated: (_) async {
            renewals++;
            problem = null;
            return true;
          },
        );
        problem = const AccessFailure(AccessProblem.unauthenticated);
        await settleAll();
        await device.sync.add(sell, const Sale('s1', 'a'));
        await settleAll();
        expect(renewals, 1);
        expect(server.applied, hasLength(1));
        expect((await device.sync.status()).needsSignIn, isFalse);
      });

      test('asks for a new sign-in if it ended in the middle', () async {
        var renewals = 0;
        final device = Device(
          server,
          backend: adapter(maxBatch: 8),
          onUnauthenticated: (_) async {
            renewals++;
            problem = null;
            return true;
          },
        );
        await settleAll();
        await addThree(device);
        problem = const AccessFailure(AccessProblem.unauthenticated);
        reached = {'1'};
        await device.sync.syncNow();
        expect(renewals, 1);
        expect(server.applied, ['1', '2', '3']);
        expect((await device.sync.status()).needsSignIn, isFalse);
      });
    });

    test('ends the wait for writes when reading works again', () async {
      for (var minutes = 5; minutes < 15; minutes++) {
        final server = ShopServer()..put(const Product('a', stock: 10));
        final device = Device(
          server,
          policy: const SyncPolicy(pullInterval: Duration(minutes: 1)),
        );
        await settleAll();
        server.beforeSend = server.beforePull = () => throw ShopServer.offline;
        await device.sync.add(sell, const Sale('s1', 'a'));
        for (var i = 0; i < minutes * 6; i++) {
          await device.advance(const Duration(seconds: 10));
        }
        final before = server.pulls;
        server.beforeSend = server.beforePull = null;
        while (server.pulls == before) {
          await device.advance(const Duration(milliseconds: 100));
        }
        expect(server.applied, hasLength(1), reason: '$minutes minutes');
        expect((await device.sync.status()).isDone, isTrue);
      }
    });

    test('ends the wait for reading when a write arrives', () async {
      final device = Device(
        server,
        policy: const SyncPolicy(pullInterval: Duration(minutes: 1)),
      );
      await settleAll();
      server.beforePull = () => throw ShopServer.offline;
      for (var i = 0; i < 60; i++) {
        await device.advance(const Duration(seconds: 10));
      }
      server.beforePull = null;
      await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      expect((await device.sync.status()).failure, isNull);
    });

    test('a write that comes due while going to rest is not missed', () async {
      for (var step = 1; step <= 12; step++) {
        final server = ShopServer()..put(const Product('a', stock: 10));
        final device = Device(server);
        await settleAll();
        server.beforeSend = () => throw ShopServer.interrupted;
        await device.sync.add(sell, const Sale('s1', 'a'));
        await settleAll();
        server.beforeSend = null;
        // The timer runs a little early, and the time comes at one of the reads.
        final due = await device.store.read(
          (reader) async => (await reader.entries(alice)).single.nextTryAt!,
        );
        final wait = due.difference(device.clock.nowUtc());
        device.clock.shiftWallClock(const Duration(milliseconds: -3));
        var reads = 0;
        device.hooked.beforeRead = () {
          if (++reads == step) {
            device.clock.shiftWallClock(const Duration(milliseconds: 3));
          }
        };
        await device.advance(wait);
        await device.advance(const Duration(seconds: 1));
        expect(server.applied, hasLength(1), reason: 'read $step');
      }
    });

    test('has no timers once everything is done', () async {
      final device = Device(server);
      await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      await device.advance(const Duration(minutes: 1));
      expect(device.clock.activeTimers, 0);
      await device.sync.close();
      await device.client.close();
      expect(device.clock.activeTimers, 0);
    });
  });

  test('a server that always fails does not get a write forever', () async {
    server.put(const Product('b', stock: 5));
    final device = Device(server, feeds: const []);
    server.beforeSend = null;
    final bad = <String>{'1'};
    var tries = 0;
    device.backend = SyncBackend(
      send: (entry, _) async {
        if (bad.contains(entry.id)) {
          tries++;
          throw const TransportFailure(
            TransportProblem.server,
            statusCode: 500,
          );
        }
        return server.handle(entry);
      },
      remembersFor: const Duration(days: 1),
    );
    await device.crash();
    await device.sync.add(sell, const Sale('s1', 'a'), id: '1');
    await device.sync.add(sell, const Sale('s2', 'b'), id: '2');
    await settleAll();
    expect(server.applied, ['2'], reason: 'others go on');
    for (var i = 0; i < 60; i++) {
      await device.advance(const Duration(seconds: 30));
    }
    expect(tries, 5);
    final entry = (await device.sync.entry('1'))!;
    expect(entry.status, OutboxStatus.uncertain);
    expect(entry.failureCode, 'server');
  });

  test('a batch where some fail keeps the others', () async {
    final device = Device(server);
    device.backend = SyncBackend.batched(
      sendAll: (entries, _) async => {
        for (final entry in entries)
          if (entry.id == '1')
            entry.id: const SendFailed(ShopServer.interrupted)
          else if (entry.id != '2')
            entry.id: server.handle(entry),
      },
      pull: server.pull,
      remembersFor: const Duration(days: 1),
    );
    server.put(const Product('a', stock: 100));
    server.beforeSend = () => throw ShopServer.offline;
    await device.crash();
    await Future.wait([
      for (var i = 1; i < 5; i++)
        device.sync.add(sell, Sale('s$i', 'a'), id: '$i'),
    ]);
    await settleAll();
    await device.sync.syncNow();
    final statuses = await device.statuses();
    expect(statuses['1'], OutboxStatus.waiting);
    expect(statuses['2'], OutboxStatus.waiting, reason: 'no result');
    expect(statuses['3'], OutboxStatus.confirmed);
    expect(statuses['4'], OutboxStatus.confirmed);
    expect((await device.sync.entry('2'))!.failureCode, 'unreadable_answer');
  });

  test('a write that the server cannot take now waits by itself', () async {
    var isBroken = true;
    final sent = <String>[];
    final device = Device(
      server,
      backend: SyncBackend.batched(
        sendAll: (entries, _) async {
          sent.addAll(entries.map((entry) => entry.id));
          return {
            for (final entry in entries)
              entry.id: isBroken && entry.id == 'bad'
                  ? const SendFailed(
                      TransportFailure(
                        TransportProblem.rateLimited,
                        retryAfter: Duration(seconds: 10),
                      ),
                    )
                  : server.handle(entry),
          };
        },
        pull: server.pull,
        remembersFor: const Duration(days: 1),
      ),
    );
    server.put(const Product('a', stock: 100));
    await device.sync.add(sell, const Sale('s', 'a'), id: 'bad');
    await settleAll();
    for (var i = 0; i < 5; i++) {
      await device.sync.add(sell, Sale('s$i', 'a'), id: '$i');
      await settleAll();
      expect((await device.sync.entry('$i'))!.status, OutboxStatus.confirmed);
    }
    expect(sent.where((id) => id == 'bad'), hasLength(1));
    await device.advance(const Duration(seconds: 9));
    expect(sent.where((id) => id == 'bad'), hasLength(1));
    isBroken = false;
    await device.advance(const Duration(seconds: 2));
    expect((await device.sync.entry('bad'))!.status, OutboxStatus.confirmed);
  });

  group('signing in', () {
    const signedOut = AccessFailure(AccessProblem.unauthenticated);

    test('again lets writes go on without anybody noticing', () async {
      var isSignedIn = false;
      final device = Device(
        server,
        onUnauthenticated: (_) async => isSignedIn = true,
      );
      await settleAll();
      server.beforeSend = () => isSignedIn ? null : throw signedOut;
      await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      expect(server.applied, hasLength(1));
      expect((await device.sync.status()).needsSignIn, isFalse);
    });

    test('is needed before anything else is sent', () async {
      final device = Device(server);
      await settleAll();
      var tries = 0;
      server.beforeSend = () {
        tries++;
        throw signedOut;
      };
      await device.sync.add(sell, const Sale('s1', 'a'));
      await device.sync.add(sell, const Sale('s2', 'a'));
      await settleAll();
      final before = tries;
      await device.advance(const Duration(hours: 5));
      expect(tries, before);
      final status = await device.sync.status();
      expect(status.needsSignIn, isTrue);
      expect(status.unsent, 2, reason: 'nothing is lost');
      expect(device.clock.activeTimers, 0);
      server.beforeSend = null;
      device.client.revalidate();
      await device.advance(const Duration(seconds: 5));
      expect(server.applied, hasLength(2));
      expect((await device.sync.status()).needsSignIn, isFalse);
    });

    test('a write that is not allowed is refused', () async {
      final device = Device(server);
      await settleAll();
      server.beforeSend = () =>
          throw const AccessFailure(AccessProblem.forbidden);
      final entry = await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      final saved = (await device.sync.entry(entry.id))!;
      expect(saved.status, OutboxStatus.rejected);
      expect(saved.failureCode, SyncEngine.forbidden);
      expect(await device.stock('a'), 10);
    });
  });

  group('storage', () {
    test('an answer that cannot be saved is asked for again', () async {
      final device = Device(server);
      await settleAll();
      server.afterSend = () =>
          device.store.commitFailure = const FormatException('disk full');
      final entry = await device.sync.add(sell, const Sale('s1', 'a'));
      await settleAll();
      expect(server.applied, [entry.id]);
      expect(device.observer.kinds, contains(DataEventKind.storageFailed));
      server.afterSend = null;
      device.store.commitFailure = null;
      await device.advance(const Duration(minutes: 2));
      expect(server.applied, [entry.id]);
      expect(
        (await device.sync.entry(entry.id))!.status,
        OutboxStatus.confirmed,
      );
      expect(await device.stock('a'), 9);
    });

    test('goes on when the store works again', () async {
      final device = Device(server);
      device.store.failure = const FormatException('locked');
      await settleAll();
      await device.advance(const Duration(minutes: 1));
      await expectLater(device.sync.outbox(), throwsA(isA<StorageFailure>()));
      device.store.failure = null;
      await device.advance(const Duration(minutes: 5));
      expect(await device.stock('a'), 10);
    });
  });

  test('events never contain private data', () async {
    final device = Device(server);
    await device.sync.add(sell, const Sale('SECRET-1', 'a'), id: 'SECRET-2');
    await device.sync.add(sell, const Sale('SECRET-3', 'a', 99));
    await settleAll();
    final text = device.observer.events.join();
    expect(text, contains('syncConfirmed'));
    expect(text, contains('syncRejected'));
    expect(text, isNot(contains('SECRET')));
    expect('${products.ref('SECRET')}', isNot(contains('SECRET')));
  });
}
