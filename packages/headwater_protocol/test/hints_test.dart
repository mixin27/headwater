@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_protocol/headwater_protocol.dart';
import 'package:headwater_sync/headwater_sync.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:test/test.dart';

import 'support/shop.dart';

final class Follower {
  Follower() {
    adapter = FakeAdapter((request, _) {
      if (request.uri.path.endsWith('/pull')) {
        pulls++;
        return json({
          'records': <Object?>[],
          'cursor': '$pulls',
          'hasMore': false,
        });
      }
      return subscribe(request);
    });
    final server = serverWith(adapter);
    sync = SyncEngine(
      client,
      store: MemorySyncStore(),
      backend: server.backend,
      collections: [products, sales],
      operations: operations,
      feeds: feeds,
      policy: const SyncPolicy(pullInterval: null),
    );
    hints = server.follow(sync);
    addTearDown(() async {
      hints.close();
      await sync.close();
      await client.close();
    });
  }

  final FakeClock clock = FakeClock();
  late final DataClient client = DataClient(
    scope: const DataScope(principal: 'anna'),
    config: ClientConfig(clock: clock),
  );
  late final FakeAdapter adapter;
  late final SyncEngine sync;
  late final ServerHints hints;
  final List<StreamController<Uint8List>> streams = [];
  late ResponseBody Function(RequestOptions request) subscribe = (_) {
    // Closed by nobody, like a connection that hangs.
    // ignore: close_sinks
    final stream = StreamController<Uint8List>();
    streams.add(stream);
    return ResponseBody(stream.stream, 200);
  };
  int pulls = 0;

  int get attempts => adapter.requests
      .where((request) => request.$1.uri.path.endsWith('/subscribe'))
      .length;

  void say(String text) => streams.last.add(utf8.encode(text));

  Future<void> settleAll() async {
    for (var i = 0; i < 60; i++) {
      await settle();
      // Dio needs a few turns of the event loop.
      if (i % 10 == 0) await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> advance(Duration time) async {
    clock.advance(time);
    await settleAll();
  }
}

const ready = 'event: ready\ndata: {}\n\n';
const changed = 'event: changed\ndata: {"feeds":["shop"]}\n\n';

void main() {
  test('changes are read when the stream is ready and at each hint', () async {
    final device = Follower();
    await device.advance(const Duration(milliseconds: 1));
    final (request, _) = device.adapter.requests.firstWhere(
      (request) => request.$1.uri.path == '/sync/v1/subscribe',
    );
    expect(request.uri.query, 'feed=shop');
    expect(request.headers['authorization'], 'Bearer anna');
    expect(device.hints.isConnected, isFalse);
    final before = device.pulls;
    device.say(ready);
    await device.settleAll();
    expect(device.hints.isConnected, isTrue);
    expect(device.pulls, before + 1);
    device.say(changed);
    await device.settleAll();
    expect(device.pulls, before + 2);
    device.say(':\n\n');
    await device.settleAll();
    expect(device.pulls, before + 2);
  });

  test('a silent connection counts as lost, a living one does not', () async {
    final device = Follower();
    await device.advance(const Duration(milliseconds: 1));
    device.say(ready);
    await device.settleAll();
    for (var i = 0; i < 10; i++) {
      await device.advance(const Duration(seconds: 25));
      device.say(':\n\n');
      await device.settleAll();
    }
    expect(device.attempts, 1);
    await device.advance(const Duration(seconds: 76));
    expect(device.hints.isConnected, isFalse);
    await device.advance(const Duration(seconds: 5));
    expect(device.attempts, 2);
  });

  test('waits grow while there is no server, and an app that returns tries at '
      'once', () async {
    final device = Follower()
      ..subscribe = (_) => throw DioException.connectionError(
        requestOptions: RequestOptions(),
        reason: 'No network',
      );
    for (var i = 0; i < 6 * 60; i++) {
      device.clock.advance(const Duration(seconds: 10));
      for (var turn = 0; turn < 5; turn++) {
        await Future<void>.delayed(Duration.zero);
      }
    }
    // An hour with at most two minutes between attempts.
    expect(device.attempts, inInclusiveRange(30, 130));
    final before = device.attempts;
    device.client.revalidate();
    await device.advance(const Duration(seconds: 1));
    expect(device.attempts, greaterThan(before));
  });

  test('without access it waits until something changes', () async {
    for (final status in [401, 403]) {
      final device = Follower()..subscribe = (_) => refusal(status, 'x');
      await device.advance(const Duration(milliseconds: 1));
      await device.advance(const Duration(hours: 1));
      expect(device.attempts, 1, reason: '$status');
      await device.client.changeScope(const DataScope(principal: 'ben'));
      await device.advance(const Duration(milliseconds: 1));
      expect(device.attempts, 2, reason: '$status');
      expect(
        device.adapter.requests.last.$1.headers['authorization'],
        'Bearer ben',
      );
    }
  });

  test('a hint for the user before does nothing', () async {
    final device = Follower();
    await device.advance(const Duration(milliseconds: 1));
    device.say(ready);
    await device.settleAll();
    // ignore: close_sinks
    final old = device.streams.single;
    await device.client.changeScope(const DataScope(principal: 'ben'));
    await device.advance(const Duration(milliseconds: 1));
    final before = device.pulls;
    if (!old.isClosed) old.add(utf8.encode(changed));
    await device.settleAll();
    expect(device.pulls, before);
    expect(device.attempts, 2);
  });

  test('nothing goes on after closing', () async {
    final device = Follower();
    await device.advance(const Duration(milliseconds: 1));
    device.say(ready);
    await device.settleAll();
    final before = device.pulls;
    device.hints.close();
    device.say(changed);
    await device.settleAll();
    expect(device.pulls, before);
    await device.advance(const Duration(hours: 1));
    expect(device.attempts, 1);
    expect(device.hints.isConnected, isFalse);
  });
}
