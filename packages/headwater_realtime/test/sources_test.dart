import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';

import 'support/harness.dart';

/// The server's side of one connection.
class _Peer {
  _Peer(this.scope);

  final DataScope scope;
  final StreamController<Object?> toClient = StreamController(sync: true);
  final List<Object?> fromClient = [];
  bool isClosed = false;

  void send(Map<String, Object?> message) => toClient.add(jsonEncode(message));

  LiveChannel get channel => LiveChannel(
    messages: toClient.stream,
    send: fromClient.add,
    close: () => isClosed = true,
  );
}

LiveFrame? _read(Object? message) {
  final json = jsonDecode(message! as String) as Map<String, Object?>;
  final topic = json['topic'] as String?;
  final LiveSignal<Object?> signal = switch (json['type']) {
    'joined' => LiveReady(position: json['at'] as int?),
    'pong' => const LiveHeartbeat(),
    'event' => LiveEvent(json['data'], position: json['at']! as int),
    _ => throw FormatException('unknown message'),
  };
  return topic == null ? LiveFrame.toAll(signal) : LiveFrame(topic, signal);
}

void main() {
  late Harness h;
  setUp(() => h = Harness());

  LiveView<int, int> sum(String name, LiveSource<int> source) => LiveView(
    key: QueryKey(['sum', name]),
    source: source,
    delivery: LiveDelivery.every,
    load: (_) => const LiveSnapshot(0, through: 0),
    apply: (value, events) => events.fold(value, (sum, e) => sum + e.data),
  );

  group('a socket', () {
    late List<_Peer> peers;
    late LiveSocket socket;
    var refuses = false;

    LiveSource<int> topic(String name) =>
        socket.topic(name, decode: (data) => data! as int);

    setUp(() {
      peers = [];
      refuses = false;
      socket = LiveSocket(
        connect: (scope) async {
          peers.add(_Peer(scope));
          if (refuses) throw offline;
          return peers.last.channel;
        },
        subscribe: (topic, after) => 'join $topic $after',
        unsubscribe: (topic) => 'leave $topic',
        read: _read,
        clock: h.clock,
      );
    });

    test('is shared, and joins and leaves each topic once', () async {
      final a = sum('a', topic('a')), b = sum('b', topic('b'));
      h.hub.watch(a).listen((_) {});
      h.hub.watch(a).listen((_) {});
      final other = h.hub.watch(b).listen((_) {});
      await settle();
      expect(peers.single.fromClient, ['join a null', 'join b null']);
      peers.single
        ..send({'topic': 'a', 'type': 'joined', 'at': 0})
        ..send({'topic': 'b', 'type': 'joined', 'at': 0});
      await settle();
      peers.single
        ..send({'topic': 'a', 'type': 'event', 'at': 1, 'data': 5})
        ..send({'topic': 'b', 'type': 'event', 'at': 1, 'data': 7});
      await h.advance(tick);
      expect(h.hub.peek(a).valueOrNull, 5);
      expect(h.hub.peek(b).valueOrNull, 7);
      await other.cancel();
      await h.advance(const Duration(seconds: 10));
      expect(peers.single.fromClient.last, 'leave b');
      expect(peers.single.isClosed, isFalse);
      h.hub.close();
      await h.advance(Duration.zero);
      expect(peers.single.isClosed, isTrue);
      expect(socket.connections, 0);
    });

    test('joins every topic once after it broke', () async {
      final views = [
        for (final n in ['a', 'b', 'c']) sum(n, topic(n)),
      ];
      for (final view in views) {
        h.hub.watch(view).listen((_) {});
      }
      await settle();
      await peers.single.toClient.close();
      await h.advance(const Duration(seconds: 1));
      expect(peers, hasLength(2));
      expect(peers[0].isClosed, isTrue);
      expect(peers[1].fromClient.toSet(), hasLength(3));
      expect(peers[1].fromClient, hasLength(3));
    });

    test('does not connect more often with more topics', () async {
      refuses = true;
      for (var i = 0; i < 20; i++) {
        h.hub.watch(sum('$i', topic('$i'))).listen((_) {});
      }
      for (var i = 0; i < 300; i++) {
        await h.advance(tick);
      }
      expect(peers.length, inInclusiveRange(4, 9));
    });

    test('of another user is another connection', () async {
      h.hub.watch(sum('a', topic('a'))).listen((_) {});
      await settle();
      unawaited(h.client.changeScope(bob));
      h.hub.watch(sum('a', topic('a'))).listen((_) {});
      await h.advance(Duration.zero);
      expect([for (final p in peers) p.scope], [alice, bob]);
      expect(peers.first.isClosed, isTrue);
    });

    test('that connects too late is closed', () async {
      final gate = Completer<LiveChannel>();
      final late = LiveSocket(
        connect: (_) => gate.future,
        subscribe: (topic, after) => 'join',
        unsubscribe: (topic) => 'leave',
        read: _read,
        clock: h.clock,
      );
      h.hub
          .watch(sum('a', late.topic('a', decode: (data) => data! as int)))
          .listen((_) {});
      await settle();
      h.hub.close();
      final peer = _Peer(alice);
      gate.complete(peer.channel);
      await h.advance(Duration.zero);
      expect(peer.isClosed, isTrue);
      expect(peer.fromClient, isEmpty);
    });

    test('is made again after a message that cannot be read', () async {
      final a = sum('a', topic('a'));
      h.hub.watch(a).listen((_) {});
      await settle();
      peers.single.send({'topic': 'a', 'type': 'nonsense'});
      await h.advance(const Duration(seconds: 1));
      expect(peers, hasLength(2));
      expect(h.hub.peek(a).failure, isA<DataFormatFailure>());
    });

    test('goes on for others if one topic cannot read its data', () async {
      final a = sum('a', topic('a')), b = sum('b', topic('b'));
      h.hub.watch(a).listen((_) {});
      h.hub.watch(b).listen((_) {});
      await settle();
      peers.single
        ..send({'topic': 'a', 'type': 'joined', 'at': 0})
        ..send({'topic': 'b', 'type': 'joined', 'at': 0});
      await settle();
      peers.single
        ..send({'topic': 'a', 'type': 'event', 'at': 1, 'data': 'text'})
        ..send({'topic': 'b', 'type': 'event', 'at': 1, 'data': 7});
      await h.advance(tick);
      expect(h.hub.peek(a).isCurrent, isFalse);
      expect(h.hub.peek(b).valueOrNull, 7);
      expect(peers, hasLength(1));
      await h.advance(const Duration(seconds: 1));
      expect(peers.single.fromClient, [
        'join a null',
        'join b null',
        'leave a',
        'join a 0',
      ]);
    });

    test('asks for a sign of life and gives up without one', () async {
      final watched = LiveSocket(
        connect: (scope) async {
          peers.add(_Peer(scope));
          return peers.last.channel;
        },
        subscribe: (topic, after) => 'join',
        unsubscribe: (topic) => 'leave',
        read: _read,
        idleTimeout: const Duration(seconds: 20),
        ping: () => 'ping',
        clock: h.clock,
      );
      h.hub
          .watch(sum('a', watched.topic('a', decode: (data) => data! as int)))
          .listen((_) {});
      await settle();
      peers.single.send({'topic': 'a', 'type': 'joined', 'at': 0});
      await h.advance(const Duration(seconds: 10));
      expect(peers.single.fromClient, ['join', 'ping']);
      peers.single.send({'type': 'pong'});
      await h.advance(const Duration(seconds: 10));
      await h.advance(const Duration(seconds: 1));
      expect(peers, hasLength(1));
      await h.advance(const Duration(seconds: 10));
      await h.advance(const Duration(seconds: 1));
      expect(peers, hasLength(2));
    });
  });

  test('polling asks for what came after the last event', () async {
    final asked = <int?>[];
    var head = 3;
    var fails = false;
    final source = pollingSource<int>(
      interval: const Duration(seconds: 5),
      clock: h.clock,
      poll: (request) async {
        asked.add(request.after);
        if (fails) throw offline;
        final after = request.after;
        return LivePoll([
          if (after != null)
            for (var i = after + 1; i <= head; i++) LiveEvent(i, position: i),
        ], position: head);
      },
    );
    final view = LiveView<List<int>, int>(
      key: QueryKey(const ['polled']),
      source: source,
      delivery: LiveDelivery.every,
      load: (_) => LiveSnapshot(upTo(head), through: head),
      apply: (value, events) => [...value, for (final e in events) e.data],
    );
    h.hub.watch(view).listen((_) {});
    await h.advance(Duration.zero);
    expect(h.hub.peek(view).status, LiveStatus.live);
    head = 5;
    await h.advance(const Duration(seconds: 5));
    await h.advance(tick);
    expect(h.hub.peek(view).valueOrNull, upTo(5));
    fails = true;
    head = 6;
    await h.advance(const Duration(seconds: 5));
    expect(h.hub.peek(view).status, LiveStatus.connecting);
    fails = false;
    await h.advance(const Duration(seconds: 1));
    await h.advance(tick);
    expect(h.hub.peek(view).valueOrNull, upTo(6));
    expect(h.hub.peek(view).status, LiveStatus.live);
    expect(asked, [null, 3, 5, 5]);
  });

  group('server-sent events', () {
    Future<List<(String, String, String?)>> read(
      List<List<int>> parts,
    ) async => [
      await for (final e in readServerSentEvents(Stream.fromIterable(parts)))
        (e.event, e.data, e.id),
    ];

    const text =
        '\uFEFF: hello\n\n'
        'event: price\r\ndata: {"a":1}\r\nid: 7\r\n\r\n'
        'data:one\rdata: two\r\r'
        'id: 8\n\n'
        'data\n\n'
        'retry: 100\nunknown: x\ndata: ü€😀\n\n'
        'data: unfinished';
    const expected = [
      ('', 'hello', null),
      ('price', '{"a":1}', '7'),
      ('message', 'one\ntwo', '7'),
      ('message', '', '8'),
      ('message', 'ü€😀', '8'),
    ];

    test('are read whatever way the bytes are cut', () async {
      final bytes = utf8.encode(text);
      expect(await read([bytes]), expected);
      for (final size in [1, 2, 3, 7]) {
        expect(
          await read([
            for (var i = 0; i < bytes.length; i += size)
              bytes.sublist(i, (i + size).clamp(0, bytes.length)),
          ]),
          expected,
          reason: 'parts of $size bytes',
        );
      }
    });

    test('that never end are refused', () async {
      await expectLater(
        readServerSentEvents(
          Stream.value(utf8.encode('data: ${'x' * 200}')),
          maxLength: 100,
        ).toList(),
        throwsFormatException,
      );
      await expectLater(
        readServerSentEvents(
          Stream.value(utf8.encode('data: xxxxx\n' * 50)),
          maxLength: 100,
        ).toList(),
        throwsFormatException,
      );
    });
  });
}
