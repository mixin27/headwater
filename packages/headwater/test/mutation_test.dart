import 'dart:async';

import 'package:headwater/headwater.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _lost = TransportFailure(TransportProblem.interrupted);

/// A server whose replies the test decides.
class _Server {
  final List<(String input, MutationContext context, Completer<String> reply)>
  sent = [];

  Future<String> send(String input, MutationContext context) {
    final reply = Completer<String>();
    sent.add((input, context, reply));
    return reply.future;
  }

  List<String> get inputs => [for (final (input, _, _) in sent) input];

  Future<void> confirm(int index) {
    sent[index].$3.complete('saved ${sent[index].$1}');
    return settle();
  }

  Future<void> fail(int index, Object error) {
    sent[index].$3.completeError(error);
    return settle();
  }
}

void main() {
  late Harness h;
  late _Server server;
  late DataMutation<String, String> save;

  setUp(() {
    h = Harness();
    server = _Server();
    save = DataMutation(send: server.send, label: 'save');
  });

  Matcher rejected<F>() => isA<MutationRejected<String>>().having(
    (o) => o.failure,
    'failure',
    isA<F>(),
  );
  Matcher uncertain<F>() => isA<MutationUncertain<String>>().having(
    (o) => o.failure,
    'failure',
    isA<F>(),
  );

  test('reports progress and the confirmed result', () async {
    final handle = h.client.mutate(save, 'a');
    expect(handle.status, MutationStatus.waiting);
    await settle();
    expect(handle.status, MutationStatus.sending);
    expect(server.sent.single.$2.operationId, handle.id);
    expect(server.sent.single.$2.scope, alice);
    await server.confirm(0);
    final outcome = await handle.outcome;
    expect((outcome as MutationConfirmed<String>).value, 'saved a');
    expect(handle.status, MutationStatus.done);
    await settle();
    expect(h.observer.kinds, [
      DataEventKind.mutationStarted,
      DataEventKind.mutationSent,
      DataEventKind.mutationConfirmed,
    ]);
  });

  test('equal writes are both sent, with different IDs', () async {
    final a = h.client.mutate(save, 'same');
    final b = h.client.mutate(save, 'same');
    await settle();
    expect(server.inputs, ['same', 'same']);
    expect(a.id, isNot(b.id));
    expect(a.id, hasLength(32));
  });

  test('a write that was never sent is retried with the same ID', () async {
    final handle = h.client.mutate(save, 'a', operationId: 'sale-1');
    await settle();
    await server.fail(0, offline);
    await h.advance(const Duration(seconds: 1));
    expect(server.sent, hasLength(2));
    expect(server.sent[1].$2.operationId, 'sale-1');
    expect(server.sent[1].$2.attempt, 2);
    await server.confirm(1);
    expect(await handle.outcome, isA<MutationConfirmed<String>>());
  });

  test('a write that may have worked is not sent again', () async {
    for (final failure in <Object>[
      _lost,
      unavailable,
      const TransportFailure(TransportProblem.timeout),
      const DataFormatFailure(),
      StateError('unknown'),
    ]) {
      final start = server.sent.length;
      final handle = h.client.mutate(save, 'a');
      await settle();
      await server.fail(start, failure);
      await h.advance(const Duration(minutes: 1));
      expect(server.sent, hasLength(start + 1), reason: '$failure');
      expect(await handle.outcome, uncertain<SourceFailure>());
    }
  });

  test('a write that had no effect is rejected', () async {
    final start = server.sent.length;
    final handle = h.client.mutate(save, 'a');
    await settle();
    await server.fail(start, const RejectedFailure(statusCode: 422));
    expect(await handle.outcome, rejected<RejectedFailure>());
  });

  group('when the server ignores repeats', () {
    setUp(() {
      save = DataMutation(send: server.send, safeToRepeat: true);
    });

    test('a lost reply is asked for again with the same ID', () async {
      final handle = h.client.mutate(save, 'a');
      await settle();
      await server.fail(0, _lost);
      await h.advance(const Duration(seconds: 1));
      expect(server.sent.map((s) => s.$2.operationId).toSet(), hasLength(1));
      await server.confirm(1);
      expect(await handle.outcome, isA<MutationConfirmed<String>>());
    });

    test('an unknown stays unknown if later tries cannot connect', () async {
      final handle = h.client.mutate(save, 'a');
      await settle();
      await server.fail(0, _lost);
      await h.advance(const Duration(seconds: 1));
      await server.fail(1, offline);
      await h.advance(const Duration(seconds: 1));
      await server.fail(2, offline);
      expect(await handle.outcome, uncertain<TransportFailure>());
    });

    test('a refusal answers the earlier tries too', () async {
      final handle = h.client.mutate(save, 'a');
      await settle();
      await server.fail(0, _lost);
      await h.advance(const Duration(seconds: 1));
      await server.fail(1, const RejectedFailure(statusCode: 409));
      expect(await handle.outcome, rejected<RejectedFailure>());
    });
  });

  test('running out of time depends on whether it was sent', () async {
    final small = Harness(maxMutations: 1);
    final sent = small.client.mutate(save, 'sent');
    final waiting = small.client.mutate(save, 'waiting');
    await settle();
    await small.advance(const Duration(seconds: 30));
    expect(server.inputs, ['sent']);
    expect(await sent.outcome, uncertain<TransportFailure>());
    expect(await waiting.outcome, rejected<TransportFailure>());
  });

  test('only an unsent write can be cancelled', () async {
    final small = Harness(maxMutations: 1);
    final sent = small.client.mutate(save, 'sent');
    final waiting = small.client.mutate(save, 'waiting');
    await settle();
    expect(sent.cancel(), isFalse);
    expect(waiting.cancel(), isTrue);
    expect(waiting.cancel(), isFalse);
    expect(await waiting.outcome, isA<MutationCancelled<String>>());
    await server.confirm(0);
    expect(await sent.outcome, isA<MutationConfirmed<String>>());
    expect(server.inputs, ['sent']);
  });

  test('a lane sends one at a time, in order, through retries', () async {
    final inLane = DataMutation<String, String>(
      send: server.send,
      lane: (input) => input.split('/').first,
    );
    final handles = [
      for (final input in ['x/1', 'x/2', 'y/1', 'x/3'])
        h.client.mutate(inLane, input),
    ];
    await settle();
    expect(server.inputs, ['x/1', 'y/1']);
    await server.fail(0, offline);
    expect(server.inputs, hasLength(2), reason: 'x/2 waits for the retry');
    await h.advance(const Duration(seconds: 1));
    expect(handles[1].cancel(), isTrue);
    await server.confirm(2);
    expect(server.inputs, ['x/1', 'y/1', 'x/1', 'x/3']);
  });

  test('a lane keeps the order of every waiting write', () async {
    final inLane = DataMutation<String, String>(
      send: server.send,
      lane: (_) => 'same',
    );
    for (final input in ['1', '2', '3', '4']) {
      h.client.mutate(inLane, input);
    }
    await settle();
    for (var i = 0; i < 4; i++) {
      expect(server.sent, hasLength(i + 1));
      await server.confirm(i);
    }
    expect(server.inputs, ['1', '2', '3', '4']);
  });

  test('the number of writes sent at once is limited', () async {
    for (var i = 0; i < 9; i++) {
      h.client.mutate(save, '$i');
    }
    await settle();
    expect(server.sent, hasLength(4));
    final small = Harness(maxMutations: 1, maxWaiting: 1);
    small.client.mutate(save, 'a');
    small.client.mutate(save, 'b');
    expect(
      await small.client.mutate(save, 'c').outcome,
      rejected<CapacityFailure>(),
    );
  });

  test('queries are out of date before the outcome is known', () async {
    final source = FakeSource<int>();
    final tagged = query(source, key: ['list'], tags: {'items'});
    final byKey = query(source, key: ['item', 1]);
    final other = query(source, key: ['other']);
    for (final q in [tagged, byKey, other]) {
      await h.load(source, q, 1);
    }
    final edit = DataMutation<String, String>(
      send: server.send,
      invalidatesTags: const {'items'},
      invalidatesKeys: (_) => [
        QueryKey(['item']),
      ],
    );
    final handle = h.client.mutate(edit, 'a');
    final stale = handle.outcome.then(
      (_) => [
        for (final q in [tagged, byKey, other]) h.client.peek(q).isStale,
      ],
    );
    await settle();
    await server.confirm(0);
    expect(await stale, [true, true, false]);

    await h.load(source, tagged, 2);
    h.client.mutate(edit, 'b');
    await settle();
    await server.fail(1, const RejectedFailure());
    expect(h.client.peek(tagged).isStale, isFalse, reason: 'nothing changed');
    h.client.mutate(edit, 'c');
    await settle();
    await server.fail(2, _lost);
    expect(h.client.peek(tagged).isStale, isTrue, reason: 'it may have');
  });

  test('a scope change never sends or reports for the wrong user', () async {
    final small = Harness(maxMutations: 1);
    final sent = small.client.mutate(save, 'sent');
    final waiting = small.client.mutate(save, 'waiting');
    await settle();
    await small.client.changeScope(bob);
    expect(await sent.outcome, uncertain<ScopeChangedFailure>());
    expect(await waiting.outcome, rejected<ScopeChangedFailure>());
    expect(
      server.sent.single.$2.cancelSignal.isCancelled,
      isFalse,
      reason: 'stopping halfway would not undo it',
    );
    await server.confirm(0);
    small.client.mutate(save, 'bob');
    await settle();
    expect(server.inputs, ['sent', 'bob']);
    expect(server.sent[1].$2.scope, bob);
  });

  test('closing settles every write', () async {
    final sent = h.client.mutate(save, 'sent');
    await settle();
    await h.client.close();
    expect(await sent.outcome, uncertain<ClosedFailure>());
    expect(() => h.client.mutate(save, 'x'), throwsA(isA<ClosedFailure>()));
  });

  test('signing in again resends a denied write once', () async {
    final auth = Harness(onUnauthenticated: (_) async => true);
    final handle = auth.client.mutate(save, 'a');
    await settle();
    await server.fail(0, signedOut);
    expect(server.sent, hasLength(2));
    expect(server.sent[1].$2.operationId, handle.id);
    await server.confirm(1);
    expect(await handle.outcome, isA<MutationConfirmed<String>>());
  });

  test('mistakes are reported before anything is sent', () async {
    h.client.mutate(save, 'a', operationId: 'one');
    expect(
      () => h.client.mutate(save, 'b', operationId: 'one'),
      throwsA(isA<ConfigurationFailure>()),
    );
    final broken = DataMutation<String, String>(
      send: server.send,
      invalidatesKeys: (_) => throw StateError('bug'),
    );
    expect(() => h.client.mutate(broken, 'c'), throwsStateError);
    await settle();
    expect(server.inputs, ['a']);
  });
}
