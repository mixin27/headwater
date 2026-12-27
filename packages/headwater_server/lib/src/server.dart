import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:shelf/shelf.dart';

import 'changes.dart';
import 'json.dart';
import 'operation.dart';
import 'store.dart';
import 'streams.dart';
import 'types.dart';

const _maxWrites = 50;
const _maxOperations = 100;

/// How long a request with writes may go on before the rest has to come again.
const _pushTime = Duration(seconds: 20);

/// How long a device waits after an unexpected error.
const _retryAfter = Duration(seconds: 5);

const _methods = {
  'capabilities': 'GET',
  'pull': 'GET',
  'push': 'POST',
  'subscribe': 'GET',
};

/// An answer that is not a result.
final class _HttpProblem implements Exception {
  const _HttpProblem(this.status, this.code);

  final int status;
  final String code;
}

const _badRequest = _HttpProblem(400, 'invalid_request');
const _tooLarge = _HttpProblem(413, 'too_large');

/// The device based its write on an older state.
final class _Outdated implements Exception {
  const _Outdated(this.records);

  final List<StoredRecord> records;
}

/// Where a device goes on. With [after], it still reads from the start.
typedef _Cursor = ({int position, ({String collection, String id})? after});

/// Answers devices that use version 1 of the headwater sync protocol.
///
/// ```dart
/// final sync = SyncServer<ShopSession, Session>(
///   store: store,
///   authenticate: (request) => sessionOf(request.headers['authorization']),
///   feeds: {'shop': const ServerFeed(collections: {'products', 'sales'})},
///   operations: {'sell': sell},
/// );
///
/// await shelf_io.serve(sync.handler, 'localhost', 8080);
/// ```
final class SyncServer<S extends SyncSession, Db> {
  /// Creates a server.
  ///
  /// - [store] is where records, changes and receipts are saved.
  /// - [authenticate] finds out who sent a request, from its headers. It returns
  ///   `null` if nobody is signed in. It is called for every request, and again
  ///   while a stream is open.
  /// - [feeds] are what devices can read, by name.
  /// - [operations] are what devices can do, by name. Nothing else can be
  ///   changed.
  /// - [path] is where the endpoints are. With `/sync`, one is `/sync/v1/pull`.
  /// - [maxBytes] is the largest body of a request, at least 1 MiB.
  /// - [maxPageSize] is the most records in a page.
  /// - [receiptDays] is how long [prune] keeps receipts, at least 30 days.
  /// - [changeDays] is how long [prune] keeps changes. A device that was away
  ///   for longer reads everything again.
  /// - [hintInterval] is the shortest time between two hints on one stream.
  /// - [onError] hears of unexpected errors, for your log. They can hold private
  ///   data. Without it, they go to `dart:developer`.
  SyncServer({
    required this.store,
    required this.authenticate,
    required Map<String, ServerFeed<S>> feeds,
    required Map<String, ServerOperation<S, Db, Object?>> operations,
    String path = '/sync',
    this.maxBytes = 1024 * 1024,
    this.maxPageSize = 500,
    this.receiptDays = 30,
    this.changeDays = 30,
    Duration hintInterval = const Duration(seconds: 1),
    this.onError,
  }) : _feeds = Map.of(feeds),
       _operations = Map.of(operations),
       _prefix = '/$path/v1/'.replaceAll(RegExp('/+'), '/') {
    // Devices rely on these without asking.
    if (maxBytes < 1024 * 1024) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'Must be at least 1 MiB');
    }
    if (receiptDays < 30) {
      throw ArgumentError.value(
        receiptDays,
        'receiptDays',
        'Must be 30 or more',
      );
    }
    RangeError.checkNotNegative(changeDays, 'changeDays');
    RangeError.checkValueInInterval(maxPageSize, 1, 1 << 31, 'maxPageSize');
    for (final MapEntry(key: name, value: feed) in _feeds.entries) {
      for (final each in [name, ...feed.collections]) {
        if (!isName(each)) {
          throw ArgumentError.value(each, 'feeds', 'Not valid');
        }
      }
      for (final collection in feed.collections) {
        if (_feedOf.containsKey(collection)) {
          throw ArgumentError.value(collection, 'feeds', 'Is in two feeds');
        }
        _feedOf[collection] = feed;
      }
    }
    for (final name in _operations.keys) {
      if (!isName(name)) {
        throw ArgumentError.value(name, 'operations', 'Not valid');
      }
    }
    _streams = ChangeStreams(
      store: store,
      interval: hintInterval,
      collectionsOf: (feed) => _feeds[feed]!.collections,
    );
  }

  /// Where records, changes and receipts are saved.
  final SyncStore<Db> store;

  /// Finds out who sent a request.
  final FutureOr<S?> Function(Request request) authenticate;

  /// The largest body of a request.
  final int maxBytes;

  /// The most records in a page.
  final int maxPageSize;

  /// How long [prune] keeps receipts.
  final int receiptDays;

  /// How long [prune] keeps changes.
  final int changeDays;

  /// Hears of unexpected errors. `where` is the endpoint.
  final void Function(Object error, StackTrace stack, String where)? onError;

  final String _prefix;
  final Map<String, ServerFeed<S>> _feeds;
  final Map<String, ServerFeed<S>> _feedOf = {};
  final Map<String, ServerOperation<S, Db, Object?>> _operations;
  late final ChangeStreams _streams;

  /// Answers requests, and other paths with the status 404.
  Handler get handler =>
      (request) async => await handle(request) ?? Response.notFound(null);

  /// Answers requests, and leaves other paths to the handler inside.
  Middleware get middleware =>
      (inner) =>
          (request) async => await handle(request) ?? await inner(request);

  /// Answers a request, or returns `null` if its path belongs to something else.
  Future<Response?> handle(Request request) async {
    // The whole path, so that it also works if the handler is mounted.
    final path = request.requestedUri.path;
    if (!path.startsWith(_prefix)) return null;
    final endpoint = path.substring(_prefix.length);
    try {
      final method = _methods[endpoint];
      if (method == null) throw const _HttpProblem(404, 'not_found');
      if (request.method != method) {
        throw const _HttpProblem(405, 'method_not_allowed');
      }
      final session = await _signIn(request);
      switch (endpoint) {
        case 'capabilities':
          return _answer(200, _capabilities());
        case 'pull':
          return _answer(200, await _pull(session, _queryOf(request)));
        case 'push':
          return _answer(200, await _push(session, request));
        default:
          final feeds = {...?_queryOf(request)['feed']};
          if (feeds.isEmpty) throw _badRequest;
          for (final name in feeds) {
            _feed(name, session);
          }
          return await _streams.open(
            session.partition,
            feeds,
            () => _isCurrent(request, session, feeds),
          );
      }
    } on _HttpProblem catch (problem) {
      return _answer(problem.status, {
        'error': {'code': problem.code},
      });
    } on Object catch (error, stack) {
      _report(error, stack, endpoint);
      return _answer(
        503,
        {
          'error': {'code': 'unavailable'},
        },
        {'retry-after': '${_retryAfter.inSeconds}'},
      );
    }
  }

  /// Changes records from the server, for example after an edit in the back
  /// office. Devices then learn about it. It either happens completely or, if
  /// [work] throws, not at all.
  ///
  /// To change your own tables in the same transaction, use `changes.db`.
  Future<T> change<T>(
    String partition,
    FutureOr<T> Function(RecordChanges<Db> changes) work,
  ) async {
    _checkScope(partition);
    return store.write(partition, (writer) async {
      final changes = RecordChanges(writer, _feedOf.keys.toSet());
      final result = await work(changes);
      await saveChanges(changes, null);
      return result;
    });
  }

  /// Drops what is older than the configured days. Call it once a day.
  Future<void> prune() {
    final now = clock.now();
    return store.prune(
      changes: now.subtract(Duration(days: changeDays)),
      receipts: now.subtract(Duration(days: receiptDays)),
    );
  }

  /// Ends all open streams. Devices connect again to another server.
  Future<void> close() => _streams.close();

  void _report(Object error, StackTrace stack, String where) {
    try {
      if (onError case final onError?) {
        onError(error, stack, where);
      } else {
        developer.log(
          'Unexpected error in $where',
          name: 'headwater',
          level: 1000,
          error: error,
          stackTrace: stack,
        );
      }
    } on Object {
      // A broken log must not change what a device is told.
    }
  }

  Future<S> _signIn(Request request) async {
    final session = await authenticate(request);
    if (session == null) throw const _HttpProblem(401, 'unauthenticated');
    _checkScope(session.partition);
    _checkScope(session.principal);
    return session;
  }

  Future<bool> _isCurrent(Request request, S before, Set<String> feeds) async {
    try {
      final now = await _signIn(request);
      return now.partition == before.partition &&
          now.principal == before.principal &&
          now.access == before.access &&
          feeds.every((name) => _mayRead(_feeds[name]!, now));
    } on _HttpProblem {
      return false;
    } on Object catch (error, stack) {
      _report(error, stack, 'subscribe');
      return false;
    }
  }

  bool _mayRead(ServerFeed<S> feed, S session) =>
      feed.mayRead?.call(session) ?? true;

  ServerFeed<S> _feed(String? name, S session) {
    if (name == null || name.isEmpty) throw _badRequest;
    final feed = _feeds[name];
    if (feed == null) throw const _HttpProblem(404, 'unknown_feed');
    if (!_mayRead(feed, session)) throw const _HttpProblem(403, 'forbidden');
    return feed;
  }

  Json _capabilities() => {
    'protocol': 1,
    'receiptDays': receiptDays,
    'maxWrites': _maxWrites,
    'maxOperations': _maxOperations,
    'maxBytes': maxBytes,
    'maxPageSize': maxPageSize,
    'subscribe': true,
    'feeds': _feeds.keys.toList(),
    'operations': [
      for (final MapEntry(key: name, value: operation) in _operations.entries)
        {'name': name, 'versions': operation.versions.toList()},
    ],
  };

  // Reading.

  Future<Json> _pull(S session, Map<String, List<String>> query) async {
    String? parameter(String name) => query[name]?.first;
    final name = parameter('feed');
    final feed = _feed(name, session);
    final asked = parameter('limit') ?? '$maxPageSize';
    if (!RegExp(r'^[1-9][0-9]{0,8}$').hasMatch(asked)) throw _badRequest;
    final limit = min(int.parse(asked), maxPageSize);
    final text = parameter('cursor');
    final collections = feed.collections.toList();
    return store.read(session.partition, (reader) async {
      final state = await reader.state();
      final owner = digestOf([
        name,
        state.epoch,
        session.principal,
        session.access,
      ]).substring(0, 16);
      final cursor = text == null ? null : _readCursor(text, owner, state);
      if (cursor != null && cursor.after == null) {
        final page = await reader.changes(
          collections,
          cursor.position,
          limit,
          session.principal,
        );
        return {
          'records': [
            for (final ChangedRecord(:record, :writes) in page.records)
              {
                ..._toWire(record, feed, session),
                if (writes.isNotEmpty) 'writes': writes,
              },
          ],
          'cursor': _writeCursor((position: page.position, after: null), owner),
          'hasMore': page.hasMore,
        };
      }
      // What changes from now on follows after the last page.
      final position = cursor?.position ?? state.position;
      final found = await reader.existing(
        collections,
        cursor?.after,
        limit + 1,
      );
      final records = found.take(limit).toList();
      final isOver = found.length <= limit;
      return {
        'records': [
          for (final record in records)
            if (_toWire(record, feed, session) case final shown
                when !shown.containsKey('removed'))
              shown,
        ],
        'cursor': _writeCursor((
          position: position,
          after: isOver
              ? null
              : (collection: records.last.collection, id: records.last.id),
        ), owner),
        'hasMore': !isOver || state.position > position,
      };
    });
  }

  // Writing.

  Future<Json> _push(S session, Request request) async {
    final type = request.headers['content-type']?.split(';').first.trim();
    if (type?.toLowerCase() != 'application/json') {
      throw const _HttpProblem(415, 'unsupported_media_type');
    }
    final writes = _readWrites(await _readBody(request, maxBytes));
    if (writes.length > _maxWrites) throw _tooLarge;

    final watch = clock.stopwatch()..start();
    final results = <Json>[];
    var isDown = false;
    for (final write in writes) {
      final id = write['id']! as String;
      if (isDown || watch.elapsed > _pushTime) {
        results.add({
          'id': id,
          'status': 'retry',
          'afterMs': isDown ? _retryAfter.inMilliseconds : 0,
        });
        continue;
      }
      final String digest;
      try {
        digest = digestOf(write['operations']);
      } on FormatException {
        results.add({'id': id, 'status': 'rejected', 'code': 'invalid_write'});
        continue;
      }
      var isOwnError = false;
      try {
        final receipt = await _apply(
          session,
          write,
          digest,
          () => isOwnError = true,
        );
        results.add({'id': id, ..._show(receipt, session)});
      } on Object catch (error, stack) {
        _report(error, stack, 'push');
        results.add(
          error is UnknownOutcome
              ? {'id': id, 'status': 'unknown'}
              : {
                  'id': id,
                  'status': 'retry',
                  'afterMs': _retryAfter.inMilliseconds,
                },
        );
        // If the store has a problem, the other writes would only wait for it.
        isDown = !isOwnError;
      }
    }
    return {'results': results};
  }

  /// Applies a write, or returns what became of it before. Calls [onOwnError] if
  /// an operation of the app failed.
  Future<Receipt> _apply(
    S session,
    Json write,
    String digest,
    void Function() onOwnError,
  ) {
    final id = write['id']! as String;
    return store.write(session.partition, (writer) async {
      final known = await writer.receipt(session.principal, id);
      if (known != null) {
        return known.digest == digest
            ? known.receipt
            : const Receipt.rejected('id_reused');
      }
      Receipt receipt;
      try {
        receipt = await writer.attempt(() async {
          final bases = _readBases(write['bases']);
          final changes = DeviceWrite<S, Db>(
            writer,
            _feedOf.keys.toSet(),
            session: session,
            id: id,
            bases: {for (final base in bases) (base.collection, base.id)},
          );
          try {
            final calls = await _readCalls(session, write['operations']);
            final outdated = await _outdated(bases, writer);
            if (outdated.isNotEmpty) throw _Outdated(outdated);
            for (final call in calls) {
              await call(changes);
            }
          } on Object {
            onOwnError();
            rethrow;
          }
          final records = await saveChanges(changes, (
            principal: session.principal,
            write: id,
          ));
          return Receipt.applied(records, ids: changes.ids);
        });
      } on Refusal catch (refusal) {
        receipt = Receipt.rejected(refusal.code);
      } on _Outdated catch (outdated) {
        receipt = Receipt.conflict(outdated.records);
      }
      await writer.saveReceipt(session.principal, id, (
        digest: digest,
        receipt: receipt,
      ));
      return receipt;
    });
  }

  Future<List<FutureOr<void> Function(DeviceWrite<S, Db>)>> _readCalls(
    S session,
    Object? operations,
  ) async {
    if (operations is! List<Object?> ||
        operations.isEmpty ||
        operations.length > _maxOperations ||
        !operations.every(
          (each) =>
              each is Json && isName(each['name']) && each['input'] is Json,
        )) {
      throw Refusal('invalid_write');
    }
    return [
      for (final each in operations.cast<Json>())
        if ((_operations[each['name']], each['version']) case (
          final operation?,
          final int version,
        ) when operation.versions.contains(version))
          await operation.prepare(session, each['input']! as Json, version)
        else
          throw Refusal('unsupported_operation'),
    ];
  }

  /// Returns the records that are not as the device knew them.
  Future<List<StoredRecord>> _outdated(
    List<Base> bases,
    StoreWriter<Db> writer,
  ) async {
    final outdated = <StoredRecord>[];
    for (final (:collection, :id, :revision) in bases) {
      final record = await writer.record(collection, id);
      final isSame = revision == null
          ? record?.value == null
          : record?.revision == revision;
      if (isSame) continue;
      outdated.add(
        record ??
            // A revision of 0 is left out of the answer, see `_toWire`.
            StoredRecord(
              collection: collection,
              id: id,
              revision: 0,
              value: null,
            ),
      );
    }
    return outdated;
  }

  /// What this user may know of a result now.
  Json _show(Receipt receipt, S session) => {
    'status': receipt.status.name,
    if (receipt.status == ReceiptStatus.rejected)
      'code': receipt.code
    else
      'records': [
        for (final record in receipt.records)
          if (_feedOf[record.collection] case final feed?
              when _mayRead(feed, session))
            _toWire(record, feed, session),
      ],
    if (receipt.ids.isNotEmpty) 'ids': receipt.idsToJson(),
  };

  Json _toWire(StoredRecord record, ServerFeed<S> feed, S session) {
    final value = record.value;
    final view = feed.view;
    final shown = value == null || view == null
        ? value
        : view(record, value, session);
    return {
      'collection': record.collection,
      'id': record.id,
      if (record.revision > 0) 'revision': '${record.revision}',
      if (shown == null) 'removed': true else 'value': shown,
    };
  }
}

Map<String, List<String>> _queryOf(Request request) {
  try {
    return request.requestedUri.queryParametersAll;
  } on Object {
    // The address has a `%` that means nothing.
    throw _badRequest;
  }
}

List<Json> _readWrites(String text) {
  final Object? body;
  try {
    body = jsonDecode(text);
  } on FormatException {
    throw _badRequest;
  }
  final writes = body is Json ? body['writes'] : null;
  if (writes is! List<Object?> ||
      writes.isEmpty ||
      !writes.every((write) => write is Json && isName(write['id']))) {
    throw _badRequest;
  }
  return writes.cast<Json>();
}

final _revision = RegExp(r'^[1-9][0-9]{0,15}$');

List<Base> _readBases(Object? json) {
  if (json == null) return const [];
  if (json is! List<Object?>) throw Refusal('invalid_write');
  return [
    for (final base in json)
      if (base
          case {
            'collection': final String collection,
            'id': final String id,
            'revision': final String? revision,
          }
          when isName(collection) &&
              isRecordId(id) &&
              (revision == null || _revision.hasMatch(revision)))
        (
          collection: collection,
          id: id,
          revision: revision == null ? null : int.parse(revision),
        )
      else
        throw Refusal('invalid_write'),
  ];
}

/// A cursor says where to go on, and to whom it belongs. It gives no access:
/// every request is checked by itself.
String _writeCursor(_Cursor cursor, String owner) {
  final json = jsonEncode([
    owner,
    cursor.position,
    if (cursor.after case (:final collection, :final id)) ...[collection, id],
  ]);
  return base64Url.encode(utf8.encode(json)).replaceAll('=', '');
}

_Cursor _readCursor(String text, String owner, PartitionState state) {
  const expired = _HttpProblem(410, 'cursor_expired');
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(text))));
  } on FormatException {
    throw expired;
  }
  if (json case [final String of, final int position, ...final after]
      when of == owner &&
          position >= state.oldest &&
          position <= state.position) {
    switch (after) {
      case []:
        return (position: position, after: null);
      case [final String collection, final String id]:
        return (position: position, after: (collection: collection, id: id));
    }
  }
  throw expired;
}

final _scope = RegExp(r'^[^\u0000]{1,200}$');

void _checkScope(String name) {
  if (!_scope.hasMatch(name)) {
    throw ArgumentError(
      'A partition or principal must have 1 to 200 characters.',
    );
  }
}

Future<String> _readBody(Request request, int maxBytes) async {
  if ((request.contentLength ?? 0) > maxBytes) throw _tooLarge;
  final parts = BytesBuilder(copy: false);
  await for (final part in request.read()) {
    if (parts.length + part.length > maxBytes) throw _tooLarge;
    parts.add(part);
  }
  try {
    return utf8.decode(parts.takeBytes());
  } on FormatException {
    throw _badRequest;
  }
}

Response _answer(int status, Json body, [Map<String, String>? headers]) =>
    Response(
      status,
      body: jsonEncode(body),
      headers: {
        'content-type': 'application/json',
        'cache-control': 'no-store',
        ...?headers,
      },
    );
