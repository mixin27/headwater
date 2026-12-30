import 'dart:async';
import 'dart:convert';

import 'package:headwater/headwater.dart';

part 'backend.dart';
part 'collection.dart';
part 'entry.dart';
part 'operation.dart';
part 'status.dart';
part 'work.dart';

/// Keeps records and unsent writes on the device, and exchanges them with a
/// server.
///
/// Create one for each client and database, and keep it as long as the client.
/// It works for the client's current scope. Writes of other scopes stay in the
/// store until the client returns to theirs, and are never sent as someone else.
///
/// ```dart
/// final sync = SyncEngine(
///   client,
///   store: DriftSyncStore(database),
///   backend: backend,
///   collections: [products, sales],
///   operations: [sell],
///   feeds: const [SyncFeed('shop', collections: {'products', 'sales'})],
/// );
///
/// await sync.add(sell, sale); // saved, and visible at once
/// ```
final class SyncEngine implements ClientExtension, Inspectable {
  /// Creates an engine for [client] and starts it.
  ///
  /// List every operation that the app ever saved, so that old writes can still
  /// be sent.
  SyncEngine(
    this.client, {
    required this.store,
    required this.backend,
    required List<SyncCollection<Object?>> collections,
    required List<SyncOperation<Object?>> operations,
    this.feeds = const [],
    this.policy = const SyncPolicy(),
  }) {
    policy._validate();
    for (final collection in collections) {
      _collections[collection.name] = collection;
    }
    for (final operation in operations) {
      _operations[operation.name] = operation;
    }
    for (final feed in feeds) {
      for (final name in feed.collections) {
        _feeds[name] = feed;
      }
    }
    final names = feeds.expand((feed) => feed.collections);
    if (_collections.length < collections.length ||
        _operations.length < operations.length ||
        _feeds.length < names.length ||
        feeds.map((feed) => feed.name).toSet().length < feeds.length) {
      throw const ConfigurationFailure(
        'Names of collections, operations and feeds must be unique, and a '
        'collection can be in one feed only.',
      );
    }
    if (!names.every(_collections.containsKey)) {
      throw const ConfigurationFailure('A feed names an unknown collection.');
    }
    if (feeds.isNotEmpty && backend.pull == null) {
      throw const ConfigurationFailure('Feeds need SyncBackend.pull.');
    }
    if (backend.maxBatch < 1) {
      throw const ConfigurationFailure('maxBatch must be at least 1.');
    }
    if (operations.any(
      (operation) =>
          operation.onConflict == OnConflict.mergeFields &&
          operation is! SyncOperation<RecordEdit>,
    )) {
      throw const ConfigurationFailure(
        'OnConflict.mergeFields works only for RecordEdits.',
      );
    }
    _link = client.attach(this);
    _wake();
  }

  /// The [OutboxEntry.failureCode] of a write that needed another one which had
  /// no effect.
  static const String missingWrite = 'missing_write';

  /// The [OutboxEntry.failureCode] of a write that the user may not make.
  static const String forbidden = 'forbidden';

  /// The client whose scope and sign-in are used.
  final DataClient client;

  /// Where everything is saved.
  final DurableSyncStore store;

  /// The server.
  final SyncBackend backend;

  /// What is read from the server.
  final List<SyncFeed> feeds;

  /// How to send and read.
  final SyncPolicy policy;

  final Map<String, SyncCollection<Object?>> _collections = {};
  final Map<String, SyncOperation<Object?>> _operations = {};
  final Map<String, SyncFeed> _feeds = {};
  late final ClientLink _link;
  final StreamController<_Change> _changes = StreamController.broadcast(
    sync: true,
  );

  /// Rises when the scope changes. Work of an earlier one is not continued.
  int _epoch = 0;
  bool _isClosed = false;
  bool _isRunning = false;

  /// Whether writes that lost their connection should not wait any longer.
  bool _endWaits = false;
  bool _isRequesting = false;

  /// Whether something happened that the loop has not looked at yet.
  bool _isDirty = false;
  int? _preparedEpoch;

  /// When the last round began to look for writes.
  DateTime? _lookedAt;
  Timer? _timer;
  Timer? _resuming;

  /// The loop must not inherit the zone of a caller, which can be a request or a
  /// database transaction.
  final Zone _zone = Zone.current;

  /// Writes that this worker is sending.
  final Set<OutboxEntry> _sending = {};
  Completer<SyncStatus>? _finished;

  /// How often the store is in use.
  int _using = 0;
  Completer<void>? _unused;

  late final _Pause _sendPause = _Pause(this);
  late final _Pause _pullPause = _Pause(this);
  Duration? _pulledAt;
  bool _pullNow = true;
  bool _needsSignIn = false;
  DataFailure? _sendFailure;
  DataFailure? _pullFailure;
  final Map<String, _PullRun> _runs = {};
  final Map<String, DownloadProgress> _downloads = {};

  /// When the effect of an accepted write is waited for no longer.
  DateTime? _awaitedUntil;

  SyncCollection<Object?> _collectionOf(RecordRef ref) =>
      _collections[ref.collection] ??
      (throw const ConfigurationFailure(
        'The collection was not given to the SyncEngine.',
      ));

  SyncOperation<Object?> _operationOf(SyncOperation<Object?> operation) =>
      identical(_operations[operation.name], operation)
      ? operation
      : throw const ConfigurationFailure(
          'The operation was not given to the SyncEngine.',
        );

  SyncFeed? _feedOf(RecordRef ref) => _feeds[ref.collection];

  DateTime get _now => _link.clock.nowUtc();

  /// How long a worker may keep a write to itself.
  Duration get _leaseTime => policy.sendTimeout + const Duration(seconds: 15);

  // Making writes.

  /// Saves a write, shows its effect and sends it when possible.
  ///
  /// When this completes, the write survives a crash. If it cannot be saved this
  /// fails, and nothing happened: with a [StorageFailure], for example because
  /// the disk is full, or with a [CapacityFailure] if too many writes wait.
  /// Errors of [SyncOperation.changes] are passed on.
  ///
  /// Pass an [id] to use your own, such as the ID of a sale. Adding the same
  /// write with the same ID again does nothing, so a double tap is harmless. IDs
  /// must be unique for the server.
  ///
  /// [after] are the IDs of writes that must be accepted first. If one of them is
  /// refused, this one is too.
  Future<OutboxEntry> add<I>(
    SyncOperation<I> operation,
    I input, {
    String? id,
    Set<String> after = const {},
  }) => _add([operation.call(input)], id, after);

  /// Saves writes that the server accepts or refuses as a whole, such as a sale
  /// with its payment. Needs [SyncBackend.acceptsGroups].
  Future<OutboxEntry> addGroup(
    List<SyncCall<Object?>> calls, {
    String? id,
    Set<String> after = const {},
  }) => _add(calls, id, after);

  /// Changes a record as it is shown now. If nothing differs, this returns
  /// `null` and saves nothing.
  Future<OutboxEntry?> edit<T>(
    RecordEdits<T> edits,
    String id,
    T Function(T value) change,
  ) {
    _checkOpen();
    return _write(client.scope, (work) async {
      final collection = edits.collection;
      final record = await _find(work.store, work.scope, collection.ref(id));
      final shown = record?.shown;
      if (shown == null) {
        throw const ConfigurationFailure('There is no such record to change.');
      }
      final before = collection._decode(shown);
      final call = _ofApp(() => edits.change(before, change(before)));
      if (call.input.fields.isEmpty) return null;
      await _checkCapacity(work);
      return _queue(work, [call], _link.newId(), const {});
    });
  }

  Future<OutboxEntry> _add(
    List<SyncCall<Object?>> calls,
    String? id,
    Set<String> after,
  ) async {
    _checkOpen();
    if (calls.isEmpty) {
      throw const ConfigurationFailure('A group needs at least one operation.');
    }
    if (calls.length > 1 && !backend.acceptsGroups) {
      throw const ConfigurationFailure(
        'The backend does not accept groups, and sending the parts one by one '
        'could leave only some of them done.',
      );
    }
    return _write(client.scope, (work) async {
      if (id != null) {
        final existing = await work.entry(id);
        if (existing != null) {
          final isSame =
              existing._calls.length == calls.length &&
              calls.indexed.every(
                (item) => _sameJson(
                  existing._calls[item.$1].toJson(),
                  item.$2._save().toJson(),
                ),
              );
          if (isSame) return existing;
          throw const ConfigurationFailure(
            'Another write with this ID was added before.',
          );
        }
      }
      for (final other in after) {
        final status = (await work.store.entry(work.scope, other))?.status;
        if (status == null ||
            !status.isOpen && status != OutboxStatus.confirmed) {
          throw const ConfigurationFailure(
            'A write can only wait for one that is in the outbox and was not '
            'refused.',
          );
        }
      }
      await _checkCapacity(work);
      return _queue(work, calls, id ?? _link.newId(), after);
    });
  }

  Future<OutboxEntry> _queue(
    _Work work,
    List<SyncCall<Object?>> calls,
    String id,
    Set<String> after,
  ) async {
    final entry = await work.add(id, calls, after);
    work.event(DataEventKind.syncQueued, entry);
    return entry;
  }

  Future<void> _checkCapacity(_Work work) async {
    final counts = await work.store.counts(work.scope);
    var open = 0;
    counts.forEach((status, count) => open += status.isOpen ? count : 0);
    if (open >= policy.maxWaiting) throw const CapacityFailure();
  }

  // Deciding about writes.

  /// Gives up a write that certainly had no effect: one that was never sent, or
  /// that was refused or met a conflict. Writes that need it are refused.
  ///
  /// Returns whether it was given up.
  Future<bool> discard(String id) => _decide(id, (work, entry) async {
    if (!entry._isUnsent && !_isStopped(entry)) return false;
    await work.discard(entry);
    return true;
  });

  /// Settles a conflict. With [keepMine] the write is sent again, based on the
  /// data that the server has now. Otherwise it is given up.
  ///
  /// Returns the write that is sent, or `null`.
  Future<OutboxEntry?> resolve(String id, {required bool keepMine}) =>
      _decide(id, (work, entry) async {
        if (entry._status != OutboxStatus.conflict) {
          throw const ConfigurationFailure('The write has no conflict.');
        }
        if (keepMine) return work.keepMine(entry);
        await work.discard(entry);
        return null;
      });

  /// Sends [calls] in place of a write that was refused or met a conflict. The
  /// new one has its own ID, because the server may remember the answer to the
  /// old one.
  Future<OutboxEntry> replace(String id, List<SyncCall<Object?>> calls) =>
      _decide(id, (work, entry) {
        if (!_isStopped(entry)) {
          throw const ConfigurationFailure(
            'Only a refused write or one with a conflict can be replaced.',
          );
        }
        if (calls.isEmpty || calls.length > 1 && !backend.acceptsGroups) {
          throw const ConfigurationFailure('The backend cannot take this.');
        }
        return work.replace(entry, calls);
      });

  /// Sends a refused write again, for example after its cause was fixed, along
  /// with writes that were refused because they needed it.
  Future<OutboxEntry> retry(String id) => _decide(id, (work, entry) async {
    if (entry._status != OutboxStatus.rejected) {
      throw const ConfigurationFailure('The write was not refused.');
    }
    return _retry(work, entry);
  });

  Future<OutboxEntry> _retry(_Work work, OutboxEntry entry) async {
    final calls = [
      for (final call in entry._calls)
        switch (_operations[call.name]) {
          final operation? => operation._again(call.input, call.version),
          null => throw const ConfigurationFailure(
            'This app does not know the operation.',
          ),
        },
    ];
    final next = await work.replace(entry, calls);
    // They wait for the new one now.
    for (final stored in await work.store.entriesAfter(work.scope, next.id)) {
      if (stored.status != OutboxStatus.rejected) continue;
      final other = work.load(stored);
      if (other._failureCode == missingWrite) await _retry(work, other);
    }
    return next;
  }

  /// Says what became of a write with an unknown outcome, after somebody checked
  /// it. If it was not [applied], it is sent again.
  Future<void> settle(String id, {required bool applied}) =>
      _decide(id, (work, entry) async {
        if (entry._status != OutboxStatus.uncertain) {
          throw const ConfigurationFailure('The outcome is not unknown.');
        }
        if (applied) return work.confirm(entry);
        entry
          .._become(OutboxStatus.waiting, work.now)
          .._maybeSent = false
          .._sentAt = null
          .._attempts = 0
          .._failures = 0
          .._failureCode = null;
        await work.save(entry);
      });

  static bool _isStopped(OutboxEntry entry) =>
      entry._status == OutboxStatus.rejected ||
      entry._status == OutboxStatus.conflict;

  Future<R> _decide<R>(
    String id,
    Future<R> Function(_Work work, OutboxEntry entry) action,
  ) {
    _checkOpen();
    return _write(client.scope, (work) async {
      final entry = await work.entry(id);
      if (entry == null) {
        throw const ConfigurationFailure('There is no write with this ID.');
      }
      return action(work, entry);
    });
  }

  // Reading.

  /// Returns the record [id] as it should be shown, or `null`.
  Future<SyncRecord<T>?> read<T>(SyncCollection<T> collection, String id) =>
      _read(
        (reader, scope) async =>
            collection._view(await _find(reader, scope, collection.ref(id))),
      );

  /// Returns all records of [collection], ordered by ID.
  Future<List<SyncRecord<T>>> readAll<T>(SyncCollection<T> collection) =>
      _read((reader, scope) => _all(reader, scope, collection));

  static Future<List<SyncRecord<T>>> _all<T>(
    SyncReader reader,
    DataScope scope,
    SyncCollection<T> collection,
  ) async => [
    for (final record in await reader.records(scope, collection.name))
      ?collection._view(record),
  ];

  /// Finds a record, also by the ID it had before the server gave it another.
  static Future<StoredRecord?> _find(
    SyncReader reader,
    DataScope scope,
    RecordRef ref,
  ) async {
    final id = await reader.assignedId(scope, ref);
    return reader.record(
      scope,
      id == null ? ref : RecordRef(ref.collection, id),
    );
  }

  /// Follows the record [id].
  ///
  /// Like all streams of an engine, it starts with the current state and leaves
  /// out states that are already outdated. It ends with a
  /// [ScopeChangedFailure] when the client changes scope.
  Stream<SyncRecord<T>?> watch<T>(SyncCollection<T> collection, String id) =>
      _watch(
        (change) =>
            change.records.any((ref) => ref.collection == collection.name),
        (reader, scope) async =>
            collection._view(await _find(reader, scope, collection.ref(id))),
      );

  /// Follows all records of [collection].
  ///
  /// Every change reads all of them again. For thousands of records, copy them
  /// to your own tables with [SyncCollection.project].
  Stream<List<SyncRecord<T>>> watchAll<T>(SyncCollection<T> collection) =>
      _watch(
        (change) =>
            change.records.any((ref) => ref.collection == collection.name),
        (reader, scope) => _all(reader, scope, collection),
      );

  /// Returns a query for all records of [collection], to use with the client and
  /// its widgets. Loading it exchanges changes with the server.
  DataQuery<List<SyncRecord<T>>> query<T>(
    SyncCollection<T> collection, {
    QueryPolicy? policy,
  }) => DataQuery(
    key: QueryKey(['headwater_sync', collection.name]),
    policy: policy,
    label: collection.name,
    owner: _CollectionOwner(this, collection),
    fetcher: (context) async {
      final status = await syncNow();
      final failure = status.failure;
      if (failure != null) throw failure;
      return readAll(collection);
    },
  );

  /// Returns the write [id], or `null` if it was not added or is long finished.
  Future<OutboxEntry?> entry(String id) => _read((reader, scope) async {
    final stored = await reader.entry(scope, id);
    return stored == null ? null : OutboxEntry._from(stored);
  });

  /// Returns the writes on this device in the order they were made. Finished
  /// ones are there for [SyncPolicy.keepFinished].
  Future<List<OutboxEntry>> outbox({Set<OutboxStatus>? statuses}) =>
      _read((reader, scope) => _outbox(reader, scope, statuses));

  static Future<List<OutboxEntry>> _outbox(
    SyncReader reader,
    DataScope scope,
    Set<OutboxStatus>? statuses,
  ) async => [
    for (final stored in await reader.entries(scope, statuses: statuses))
      OutboxEntry._from(stored),
  ];

  /// Follows [outbox].
  Stream<List<OutboxEntry>> watchOutbox({Set<OutboxStatus>? statuses}) =>
      _watch(
        (change) => change.entries,
        (reader, scope) => _outbox(reader, scope, statuses),
      );

  /// Returns what there is to do now.
  Future<SyncStatus> status() => _read(_status);

  /// Follows [status].
  Stream<SyncStatus> watchStatus() => _watch((_) => true, _status);

  Future<SyncStatus> _status(SyncReader reader, DataScope scope) async {
    DateTime? pulledAt;
    var isPulled = feeds.isNotEmpty;
    for (final feed in feeds) {
      final time = (await reader.checkpoint(scope, feed.name))?.pulledAt;
      if (time == null) {
        isPulled = false;
      } else if (pulledAt == null || time.isBefore(pulledAt)) {
        pulledAt = time;
      }
    }
    final waiting = await reader.entries(
      scope,
      statuses: {OutboxStatus.waiting, OutboxStatus.sending},
    );
    return SyncStatus._(
      counts: await reader.counts(scope),
      isSyncing: _isRequesting,
      failure: _sendFailure ?? _pullFailure,
      needsSignIn: _needsSignIn,
      pulledAt: isPulled ? pulledAt : null,
      oldestAt: waiting.firstOrNull?.createdAt,
      downloads: Map.unmodifiable(_downloads),
    );
  }

  // Other scopes.

  /// Returns the writes of [scope] that did not reach the server or need
  /// attention. Use it before a user signs out, or to save them elsewhere.
  Future<List<OutboxEntry>> unfinished(DataScope scope) async {
    final entries = await _guard(
      () => store.read((reader) => _outbox(reader, scope, null)),
    );
    return [
      for (final entry in entries)
        if (entry._status.isOpen || entry._status == OutboxStatus.rejected)
          entry,
    ];
  }

  /// Removes all records and finished writes of [scope], for example after a
  /// user signed out.
  ///
  /// If there are [unfinished] writes, this fails with a [ConfigurationFailure]
  /// unless [discardUnfinished] is set. They exist only on this device.
  Future<void> clear(DataScope scope, {bool discardUnfinished = false}) async {
    _checkOpen();
    await _write(scope, (work) async {
      final entries = await work.store.entries(scope);
      if (!discardUnfinished &&
          entries.any(
            (entry) =>
                entry.status.isOpen || entry.status == OutboxStatus.rejected,
          )) {
        throw const ConfigurationFailure(
          'There are writes that did not reach the server.',
        );
      }
      final gone = <String, Map<String, String?>>{};
      for (final collection in _collections.values) {
        for (final record in await work.store.records(scope, collection.name)) {
          (gone[collection.name] ??= {})[record.ref.id] = null;
          work.changed.add(record.ref);
        }
      }
      await work.store.clear(scope);
      work.entriesChanged = true;
      for (final MapEntry(:key, :value) in gone.entries) {
        await _collections[key]!._project(scope, value);
      }
    });
    // What was read in the meantime is gone too.
    if (scope == client.scope && !_isClosed) {
      _restart();
      _wake();
    }
  }

  // Exchanging changes.

  /// Sends and reads now, and completes when nothing more can be done.
  ///
  /// It does not wait for the next try after a lost connection. A write that
  /// the server answered with an error still waits for its time.
  ///
  /// It does not fail if the server cannot be reached. See [SyncStatus.failure].
  Future<SyncStatus> syncNow() {
    _checkOpen();
    final finished = _finished ??= Completer();
    _resume();
    return finished.future;
  }

  /// Takes records that arrived in another way, such as over a live connection.
  /// Each one needs a [RemoteRecord.revision], because it can be older than what
  /// is known here.
  Future<void> receive(List<RemoteRecord> records) async {
    _checkOpen();
    if (records.any((record) => record.revision == null)) {
      throw const ConfigurationFailure('Received records need a revision.');
    }
    await _write(client.scope, (work) async {
      for (final record in records) {
        await work.take(record);
      }
    });
  }

  /// Stops the engine and waits until it no longer uses the store. Then the
  /// database can be closed. The client stays open.
  Future<void> close() async {
    if (!_isClosed) {
      final scope = client.scope;
      final sending = _sending.toList();
      _link.detach();
      _end();
      // The next engine then does not have to wait for the end of the leases.
      if (sending.isNotEmpty) {
        try {
          await _write(scope, (work) async {
            for (final sent in sending) {
              final entry = await _leased(work, sent);
              if (entry == null) continue;
              await _handleFailure(
                work,
                entry,
                const ClosedFailure(),
                mayHaveBeenApplied: true,
              );
            }
          });
        } on DataFailure {
          // The leases end by themselves.
        }
      }
    }
    if (_using > 0) await (_unused ??= Completer()).future;
  }

  void _end() {
    _isClosed = true;
    _restart();
    _changes.add(const _Change.ended(ClosedFailure()));
    _finished?.completeError(const ClosedFailure(), StackTrace.current);
    _finished?.future.ignore();
    _finished = null;
    unawaited(_changes.close());
  }

  /// Forgets everything about running requests.
  void _restart() {
    _epoch++;
    _timer?.cancel();
    _timer = null;
    _resuming?.cancel();
    _resuming = null;
    _runs.clear();
    _downloads.clear();
    _awaitedUntil = null;
    _pullNow = true;
    _pulledAt = null;
    _needsSignIn = false;
    _sendFailure = null;
    _pullFailure = null;
    _sendPause.reset();
    _pullPause.reset();
  }

  void _resume() {
    _sendPause.reset();
    _pullPause.reset();
    _needsSignIn = false;
    _pullNow = true;
    _endWaits = true;
    _wake();
  }

  @override
  void scopeChanged() {
    _restart();
    _changes.add(const _Change.ended(ScopeChangedFailure()));
    // The listeners of the finished work belong to the old scope.
    _finished?.completeError(const ScopeChangedFailure(), StackTrace.current);
    _finished?.future.ignore();
    _finished = null;
    _wake();
  }

  @override
  void revalidate(Duration delay) {
    if (_isClosed) return;
    _resuming?.cancel();
    _resuming = _link.clock.schedule(delay, _resume);
  }

  @override
  void clientClosed() {
    if (!_isClosed) _end();
  }

  void _checkOpen() {
    if (_isClosed || client.isClosed) throw const ClosedFailure();
  }

  // The loop. Only one runs, so sending and reading take turns.

  void _wake() {
    if (_isClosed) return;
    _isDirty = true;
    if (_isRunning) return;
    _isRunning = true;
    // The client may be in the middle of a change.
    _zone.scheduleMicrotask(() => unawaited(_loop()));
  }

  Future<void> _loop() async {
    while (_isDirty && !_isClosed) {
      _isDirty = false;
      final epoch = _epoch;
      try {
        await _round(client.scope, epoch);
      } on DataFailure catch (failure) {
        _noteStorage(failure, epoch);
      }
    }
    _isRunning = false;
    if (_isClosed) return;
    _setRequesting(false);
    unawaited(_rest(_epoch));
  }

  void _noteStorage(DataFailure failure, int epoch) {
    if (epoch != _epoch) return;
    _sendFailure = failure;
    _sendPause.extend(_retryAfter(failure));
    _link.emit(DataEventKind.storageFailed);
  }

  Future<void> _round(DataScope scope, int epoch) async {
    _sendPause.checkTime();
    _pullPause.checkTime();
    _lookedAt = _now;
    if (_preparedEpoch != epoch) {
      await _prepare(scope);
      if (epoch != _epoch) return;
      _preparedEpoch = epoch;
    }
    // If a write is tried in this round, it shows itself whether that works.
    final wasPaused = _sendPause.isActive;
    await _recoverLeases(scope);
    if (_endWaits) {
      _endWaits = false;
      await _endLostWaits(scope);
    }
    for (var i = 0; i < 20 && epoch == _epoch; i++) {
      if (_needsSignIn || _sendPause.isActive) break;
      if (!await _hasWork(scope)) break;
      final batches = await _claim(scope);
      if (batches.isEmpty) break;
      if (_isClosed) return;
      if (epoch != _epoch) {
        // The lease ends by itself, but there is no reason to wait for it.
        await _giveBack(scope, batches);
        return;
      }
      _setRequesting(true);
      await Future.wait([
        for (final batch in batches) _send(scope, epoch, batch),
      ]);
      _isDirty = true;
    }
    if (epoch != _epoch) return;
    await _pull(scope, epoch, wasPaused: wasPaused);
  }

  /// Lets writes go now whose connection was lost. Those that the server
  /// answered with an error keep waiting, because their attempts are counted.
  Future<void> _endLostWaits(DataScope scope) async {
    final next = await _guard(
      () => store.read((reader) => reader.nextTime(scope, _now)),
    );
    if (next == null) return;
    await _write(scope, (work) async {
      final waiting = await work.store.entries(
        scope,
        statuses: {OutboxStatus.waiting},
      );
      for (final stored in waiting) {
        if (stored.nextTryAt == null) continue;
        final entry = work.load(stored);
        if (!_lostConnection.contains(entry._failureCode)) continue;
        entry._nextTryAt = null;
        await work.save(entry);
      }
    }, wakes: false);
  }

  static final Set<String> _lostConnection = {
    TransportProblem.interrupted.name,
    TransportProblem.timeout.name,
  };

  /// Brings what is shown in line with this version of the app.
  Future<void> _prepare(DataScope scope) => _write(scope, (work) async {
    await work.store.removeFinished(
      scope,
      work.now.subtract(policy.keepFinished),
    );
    for (final stored in await work.store.entries(scope, shows: true)) {
      work.touched.addAll(stored.records);
    }
  }, wakes: false);

  /// Sets the timer for the next thing to do, and answers [syncNow].
  Future<void> _rest(int epoch) async {
    DateTime? next;
    SyncStatus? status;
    try {
      final scope = client.scope;
      next = await _guard(
        () => store.read((reader) {
          // A write can have come due after the last look. Timers can also run
          // a little before the time on the device's clock.
          final now = _now;
          final lookedAt = _lookedAt;
          return reader.nextTime(
            scope,
            lookedAt != null && lookedAt.isBefore(now) ? lookedAt : now,
          );
        }),
      );
      if (_finished != null) status = await this.status();
    } on DataFailure catch (failure) {
      _noteStorage(failure, epoch);
    }
    if (epoch != _epoch || _isRunning || _isClosed) return;
    if (status != null) {
      _finished?.complete(status);
      _finished = null;
    } else if (_sendFailure case final failure? when _finished != null) {
      _finished!.completeError(failure, StackTrace.current);
      _finished!.future.ignore();
      _finished = null;
    }
    final interval = policy.pullInterval;
    final pulledAt = _pulledAt;
    final waits = [
      if (!_needsSignIn) ...[
        ?_sendPause.left ?? next?.difference(_now),
        if (feeds.isNotEmpty) ...[
          ?_pullPause.left ??
              (interval == null || pulledAt == null
                  ? null
                  : pulledAt + interval - _link.clock.elapsed()),
          if (!_pullPause.isActive) ?_awaitedUntil?.difference(_now),
        ],
      ],
    ];
    _timer?.cancel();
    if (waits.isEmpty) return;
    var wait = waits.reduce((a, b) => a < b ? a : b);
    if (wait < const Duration(milliseconds: 1)) {
      wait = const Duration(milliseconds: 1);
    }
    _timer = _link.clock.schedule(wait, _wake);
  }

  void _notify(_Change change) {
    if (!_isClosed) _changes.add(change);
  }

  void _setRequesting(bool value) {
    if (_isRequesting == value) return;
    _isRequesting = value;
    _notify(const _Change({}, entries: false));
  }

  // Sending.

  /// Whether a write can be sent now. Looking first saves a write to the disk.
  Future<bool> _hasWork(DataScope scope) => _guard(
    () => store.read((reader) async {
      if ((await _ready(reader, scope, 1)).isNotEmpty) return true;
      final counts = await reader.counts(scope);
      if ((counts[OutboxStatus.waiting] ?? 0) == 0) _sendFailure = null;
      return false;
    }),
  );

  Future<List<StoredEntry>> _ready(
    SyncReader reader,
    DataScope scope,
    int limit,
  ) => reader.ready(
    scope,
    now: _now,
    latest: _now.add(policy.maxDelay * 2),
    limit: limit,
  );

  /// Reserves writes for this worker.
  Future<List<List<OutboxEntry>>> _claim(DataScope scope) =>
      _write(scope, (work) async {
        final batches = <List<OutboxEntry>>[];
        while (batches.length < policy.maxRequests) {
          final ready = await _ready(work.store, scope, backend.maxBatch);
          final batch = <OutboxEntry>[];
          for (final stored in ready) {
            final entry = work.load(stored);
            if (!work.canRead(entry)) {
              // Another version of the app made it. Look again after a while.
              entry
                .._failureCode = 'unknown_operation'
                .._nextTryAt = work.now.add(policy.maxDelay);
              await work.save(entry);
              continue;
            }
            if (entry._maybeSent && !_canRepeat(entry) && !_canLookUp(entry)) {
              entry._become(OutboxStatus.uncertain, work.now);
              await work.save(entry);
              work.event(DataEventKind.syncUncertain, entry);
              continue;
            }
            batch.add(entry);
          }
          if (batch.isEmpty) {
            if (ready.isEmpty) break;
            continue;
          }
          for (final entry in batch) {
            entry
              .._become(OutboxStatus.sending, work.now)
              .._lease = _link.newId()
              .._leaseUntil = work.now.add(_leaseTime)
              .._attempts += 1
              .._sentAt ??= work.now;
            await work.save(entry);
          }
          batches.add(batch);
        }
        return batches;
      }, wakes: false);

  /// Whether the server still recognizes the ID of a write that was sent.
  bool _canRepeat(OutboxEntry entry) {
    final window = backend.remembersFor;
    final sentAt = entry._sentAt;
    return window != null &&
        sentAt != null &&
        _now.difference(sentAt) + policy.sendTimeout < window;
  }

  bool _canLookUp(OutboxEntry entry) => backend.lookUp != null;

  Future<void> _giveBack(DataScope scope, List<List<OutboxEntry>> batches) =>
      _write(scope, (work) async {
        for (final sent in batches.expand((batch) => batch)) {
          final entry = await _leased(work, sent);
          if (entry == null) continue;
          await _returnUnsent(work, entry);
        }
      }, wakes: false);

  /// Returns the current state of an entry if this worker still holds it.
  Future<OutboxEntry?> _leased(_Work work, OutboxEntry sent) async {
    final entry = await work.entry(sent.id);
    return entry != null &&
            entry._status == OutboxStatus.sending &&
            entry._lease == sent._lease
        ? entry
        : null;
  }

  static Future<void> _returnUnsent(_Work work, OutboxEntry entry) {
    entry
      .._become(OutboxStatus.waiting, work.now)
      .._attempts -= 1;
    if (!entry._maybeSent) entry._sentAt = null;
    return work.save(entry);
  }

  Future<void> _send(
    DataScope scope,
    int epoch,
    List<OutboxEntry> batch,
  ) async {
    _sending.addAll(batch);
    try {
      await _exchange(scope, epoch, batch);
    } finally {
      _sending.removeAll(batch);
    }
  }

  Future<void> _exchange(
    DataScope scope,
    int epoch,
    List<OutboxEntry> batch,
  ) async {
    // What the server accepted before now is part of every record it returns.
    final known = await _acceptedEntries(scope);
    if (epoch != _epoch || _isClosed) return _tryGiveBack(scope, batch);
    final results = <String, SendResult>{};
    DataFailure? failure;
    var mayHaveBeenApplied = false;
    final toSend = <OutboxEntry>[];
    for (final entry in batch) {
      if (!entry._maybeSent || _canRepeat(entry)) {
        toSend.add(entry);
        continue;
      }
      try {
        final result = await _lookUp(entry);
        result == null ? toSend.add(entry) : results[entry.id] = result;
      } on SourceFailure catch (problem) {
        results[entry.id] = SendFailed(problem);
      } on DataFailure catch (problem) {
        results[entry.id] = SendFailed(FetchFailure(problem, StackTrace.empty));
      }
      if (epoch != _epoch || _isClosed) return _tryGiveBack(scope, batch);
    }
    if (toSend.isNotEmpty) {
      final outcome = await client
          .mutate(
            DataMutation<List<OutboxEntry>, Map<String, SendResult>>(
              send: _call,
              timeout: policy.sendTimeout,
              retry: const RetryPolicy.none(),
              label: 'headwater_sync',
            ),
            toSend,
          )
          .outcome;
      switch (outcome) {
        case MutationConfirmed(:final value):
          for (final entry in toSend) {
            results[entry.id] =
                value[entry.id] ??
                const SendFailed(DataFormatFailure(cause: 'No result'));
          }
        case MutationRejected(failure: final problem):
          failure = problem;
        case MutationUncertain(failure: final problem):
          failure = problem;
          mayHaveBeenApplied = true;
        case MutationCancelled():
          failure = const CancelledFailure();
      }
    }
    if (_isClosed) return;
    final postponed = results.values.whereType<SendPostponed>().toList();
    final isAllPostponed = postponed.length == batch.length;
    await _write(scope, (work) async {
      for (final sent in batch) {
        final entry = await _leased(work, sent);
        // Another worker took over, or an echo confirmed it.
        if (entry == null) continue;
        final result = results[sent.id];
        if (result == null) {
          await _handleFailure(
            work,
            entry,
            failure!,
            mayHaveBeenApplied: mayHaveBeenApplied,
          );
        } else {
          await _handleResult(
            work,
            entry,
            result,
            known,
            isAllPostponed: isAllPostponed,
          );
        }
      }
    });
    if (epoch != _epoch) return;
    if (isAllPostponed) {
      _sendFailure = RejectedFailure(code: postponed.first.code);
      _sendPause.extend(postponed.first.retryAfter);
      return _notify(const _Change({}, entries: false));
    }
    final problems = [
      ?failure,
      for (final result in results.values)
        if (result is SendFailed) result.failure,
    ];
    final signedOut = problems
        .whereType<AccessFailure>()
        .where((failure) => failure.problem == AccessProblem.unauthenticated)
        .firstOrNull;
    // One write with a problem of its own does not hold up the others.
    final isAnswered =
        failure == null &&
        (problems.length < batch.length ||
            batch.length == 1 && toSend.isNotEmpty && backend.sendAll != null);
    // The others are sent next. If the problem is still there, they show it.
    _noteSending(isAnswered ? null : signedOut ?? problems.firstOrNull);
  }

  Future<void> _tryGiveBack(DataScope scope, List<OutboxEntry> batch) =>
      _isClosed ? Future.value() : _giveBack(scope, [batch]);

  FutureOr<Map<String, SendResult>> _call(
    List<OutboxEntry> entries,
    MutationContext context,
  ) async {
    final sendAll = backend.sendAll;
    final results = sendAll != null
        ? await sendAll(entries, context)
        : {entries.single.id: await backend.send!(entries.single, context)};
    // An adapter may report for each write what stopped the whole request.
    final problems = [
      for (final entry in entries)
        if (results[entry.id] case SendFailed(
          :final failure,
        ) when _isShared(failure))
          failure,
    ];
    if (problems.length == entries.length) throw problems.first;
    return results;
  }

  /// Whether a problem says nothing about the write itself.
  static bool _isShared(DataFailure? failure) =>
      _isOffline(failure) ||
      failure is AccessFailure &&
          failure.problem == AccessProblem.unauthenticated;

  static bool _isOffline(DataFailure? failure) =>
      failure is TransportFailure &&
      failure.problem == TransportProblem.offline;

  Future<SendResult?> _lookUp(OutboxEntry entry) =>
      _ask(policy.sendTimeout, (context) => backend.lookUp!(entry, context));

  /// Makes a request that changes nothing on the server.
  ///
  /// It takes the place of a write in the client's limits. A query that waits
  /// for this engine holds the place of a read, so the two could otherwise wait
  /// for each other.
  Future<R> _ask<R>(
    Duration timeout,
    Future<R> Function(QueryContext context) request,
  ) async {
    final outcome = await client
        .mutate(
          DataMutation<void, R>(
            send: (_, context) => request(
              QueryContext(
                scope: context.scope,
                cancelSignal: context.cancelSignal,
                operationId: context.operationId,
                attempt: context.attempt,
              ),
            ),
            timeout: timeout,
            retry: const RetryPolicy.none(),
            label: 'headwater_sync',
          ),
          null,
        )
        .outcome;
    return switch (outcome) {
      MutationConfirmed(:final value) => value,
      MutationRejected(:final failure) => throw failure,
      MutationUncertain(:final failure) => throw failure,
      MutationCancelled() => throw const CancelledFailure(),
    };
  }

  Future<List<StoredEntry>> _shownAccepted(DataScope scope) => _guard(
    () => store.read(
      (reader) => reader.entries(
        scope,
        statuses: {OutboxStatus.confirmed},
        shows: true,
      ),
    ),
  );

  /// The writes whose effect is in everything that the server sends from now
  /// on, but that are still laid on top here.
  Future<Set<String>> _acceptedEntries(DataScope scope) async {
    final now = _now;
    final accepted = <String>{};
    DateTime? awaitedUntil;
    for (final stored in await _shownAccepted(scope)) {
      final until = OutboxEntry._awaitedUntilOf(stored);
      if (until == null ||
          !until.isAfter(now) ||
          // Else the device's clock was changed.
          until.isAfter(now.add(policy.maxEffectDelay))) {
        accepted.add(stored.id);
      } else if (awaitedUntil == null || until.isBefore(awaitedUntil)) {
        awaitedUntil = until;
      }
    }
    if (scope == client.scope) _awaitedUntil = awaitedUntil;
    return accepted;
  }

  Future<void> _handleResult(
    _Work work,
    OutboxEntry entry,
    SendResult result,
    Set<String> known, {
    required bool isAllPostponed,
  }) async {
    switch (result) {
      case SendAccepted(:final records, :final ids, :final isEffectPending):
        await work.confirm(
          entry,
          records: records,
          ids: ids,
          known: known,
          isEffectPending: isEffectPending,
        );
      case SendPostponed(:final retryAfter):
        if (isAllPostponed) {
          await _returnUnsent(work, entry);
        } else {
          await _wait(work, entry, retryAfter);
        }
        work.event(DataEventKind.syncRetryScheduled, entry, 'rejected');
      case SendUncertain(:final code):
        entry
          .._maybeSent = true
          .._failureCode = code
          .._become(OutboxStatus.uncertain, work.now);
        await work.save(entry);
        work.event(DataEventKind.syncUncertain, entry);
      case SendRefused(:final code):
        await work.reject(entry, code);
      case SendConflict(:final records):
        await work.meetConflict(entry, records, known);
      case SendFailed(:final failure):
        await _handleFailure(
          work,
          entry,
          failure,
          mayHaveBeenApplied: failure.mayHaveBeenApplied,
          isOwn: true,
        );
    }
  }

  Future<void> _handleFailure(
    _Work work,
    OutboxEntry entry,
    DataFailure failure, {
    required bool mayHaveBeenApplied,
    bool isOwn = false,
  }) async {
    // The server already has it, whatever happened to its answer.
    if (!entry._isInParts &&
        entry._records.isNotEmpty &&
        entry._covered.containsAll(entry._records)) {
      return work.confirm(entry);
    }
    if (failure is RejectedFailure) {
      return work.reject(entry, failure.code ?? 'rejected');
    }
    if (failure case AccessFailure(problem: AccessProblem.forbidden)) {
      return work.reject(entry, forbidden);
    }
    if (!mayHaveBeenApplied) {
      if (isOwn && failure is TransportFailure && !_isOffline(failure)) {
        await _wait(work, entry, failure.retryAfter);
      } else {
        await _returnUnsent(work, entry);
      }
      if (failure is! AccessFailure) {
        work.event(DataEventKind.syncRetryScheduled, entry, failure.reason);
      }
      return;
    }
    entry
      .._maybeSent = true
      .._failureCode = _codeOf(failure);
    if (failure is SourceFailure && !failure.canRetry) entry._failures++;
    if ((_canRepeat(entry) || _canLookUp(entry)) &&
        entry._failures < policy.maxAttempts) {
      entry._become(OutboxStatus.waiting, work.now);
      // The end of a scope or client is no reason to wait.
      if (failure is SourceFailure) {
        entry._nextTryAt = work.now.add(
          _delay(entry._attempts, _retryAfter(failure)),
        );
      }
      await work.save(entry);
      work.event(DataEventKind.syncRetryScheduled, entry, failure.reason);
    } else {
      entry._become(OutboxStatus.uncertain, work.now);
      await work.save(entry);
      work.event(DataEventKind.syncUncertain, entry, failure.reason);
    }
  }

  /// Lets only this write wait, because the server answered others.
  Future<void> _wait(_Work work, OutboxEntry entry, Duration? retryAfter) {
    entry
      .._become(OutboxStatus.waiting, work.now)
      .._nextTryAt = work.now.add(_delay(entry._attempts, retryAfter));
    if (!entry._maybeSent) entry._sentAt = null;
    return work.save(entry);
  }

  static String _codeOf(DataFailure failure) => switch (failure) {
    TransportFailure(:final problem) => problem.name,
    DataFormatFailure() => 'unreadable_answer',
    _ => 'no_answer',
  };

  static Duration? _retryAfter(DataFailure failure) =>
      failure is TransportFailure ? failure.retryAfter : null;

  Duration _delay(int attempt, Duration? retryAfter) {
    var ceiling = policy.baseDelay;
    for (var i = 1; i < attempt && ceiling < policy.maxDelay; i++) {
      ceiling *= 2;
    }
    if (ceiling > policy.maxDelay) ceiling = policy.maxDelay;
    // Not less than half, so that a poor connection is not flooded.
    final wait = ceiling * (0.5 + 0.5 * _link.random.nextDouble());
    return retryAfter != null && retryAfter > wait ? retryAfter : wait;
  }

  void _noteSending(DataFailure? failure) {
    if (failure is RejectedFailure) failure = null;
    _sendFailure = failure;
    if (failure == null) {
      _sendPause.reset();
      if (_isOffline(_pullFailure)) _pullPause.reset();
    } else if (failure case AccessFailure(
      problem: AccessProblem.unauthenticated,
    )) {
      _needsSignIn = true;
    } else if (failure is! SourceFailure || failure.canRetry) {
      _sendPause.extend(_retryAfter(failure));
    }
    _notify(const _Change({}, entries: false));
  }

  /// Takes over writes whose worker did not finish, for example because the app
  /// was killed. They may have reached the server.
  Future<void> _recoverLeases(DataScope scope) async {
    final sending = await _guard(
      () => store.read(
        (reader) => reader.entries(scope, statuses: {OutboxStatus.sending}),
      ),
    );
    if (sending.isEmpty) return;
    await _write(scope, (work) async {
      for (final stored in sending) {
        final entry = await work.entry(stored.id);
        final until = entry?._leaseUntil;
        if (entry == null ||
            entry._status != OutboxStatus.sending ||
            until != null &&
                until.isAfter(work.now) &&
                // Else the device's clock was changed.
                !until.isAfter(work.now.add(_leaseTime * 2))) {
          continue;
        }
        await _handleFailure(
          work,
          entry,
          const ClosedFailure(),
          mayHaveBeenApplied: true,
        );
      }
    }, wakes: false);
  }

  // Reading from the server.

  Future<void> _pull(
    DataScope scope,
    int epoch, {
    required bool wasPaused,
  }) async {
    if (feeds.isEmpty || _needsSignIn || _pullPause.isActive) return;
    final interval = policy.pullInterval;
    final pulledAt = _pulledAt;
    if (!_pullNow &&
        _runs.isEmpty &&
        !(interval != null &&
            pulledAt != null &&
            _link.clock.elapsed() - pulledAt >= interval) &&
        !await _isDataMissing(scope)) {
      return;
    }
    _pullNow = false;
    _setRequesting(true);
    try {
      for (final feed in feeds) {
        if (!await _pullFeed(scope, epoch, feed)) return;
      }
      _pulledAt = _link.clock.elapsed();
      _pullFailure = null;
      _pullPause.reset();
      if (wasPaused && _isOffline(_sendFailure)) {
        _sendPause.reset();
        _endWaits = true;
        _isDirty = true;
      }
      _link.emit(DataEventKind.syncPulled);
      _notify(const _Change({}, entries: false));
    } on DataFailure catch (failure) {
      if (epoch != _epoch) return;
      _runs.clear();
      _pullFailure = failure;
      if (failure case AccessFailure(problem: AccessProblem.unauthenticated)) {
        _needsSignIn = true;
      } else {
        _pullNow = true;
        _pullPause.extend(_retryAfter(failure));
      }
      _link.emit(DataEventKind.syncPullFailed, reason: failure.reason);
      _notify(const _Change({}, entries: false));
    }
  }

  /// Whether the server accepted writes whose results are not here yet.
  Future<bool> _isDataMissing(DataScope scope) async =>
      (await _shownAccepted(scope)).isNotEmpty;

  /// Reads a feed. Returns `false` if it is not finished.
  Future<bool> _pullFeed(DataScope scope, int epoch, SyncFeed feed) async {
    final run = _runs[feed.name] ??= _PullRun(await _acceptedEntries(scope));
    if (run.isDone) return true;
    for (var i = 0; epoch == _epoch && !_isClosed; i++) {
      // Let new writes go first.
      if (i == 20) {
        _pullNow = true;
        _isDirty = true;
        return false;
      }
      final start = await _guard(
        () => store.read((reader) => reader.checkpoint(scope, feed.name)),
      );
      final isOutdated = start != null && start.version != feed.version;
      final cursor = isOutdated ? null : start?.cursor;
      if (epoch != _epoch) return false;
      final isComplete =
          isOutdated ||
          (start?.isRebuilding ?? true) ||
          start?.pulledAt == null;
      if (isComplete && (cursor == null || _downloads[feed.name] == null)) {
        final count = cursor == null
            ? 0
            : await _countLoaded(scope, feed, start!);
        if (epoch != _epoch) return false;
        _downloads[feed.name] = DownloadProgress._(count, null);
        _notify(const _Change({}, entries: false));
      }
      final page = await _loadPage(feed, cursor);
      if (epoch != _epoch || _isClosed) return false;
      if (page.isExpired && (cursor == null || run.wasExpired) ||
          !page.isExpired && page.hasMore && page.cursor == cursor) {
        throw const DataFormatFailure(cause: 'The feed makes no progress');
      }
      if (page.isExpired) run.wasExpired = true;
      final isOver = await _write(
        scope,
        (work) => _takePage(work, feed, start, isOutdated, page, run.known),
        wakes: false,
      );
      // Another worker was faster. Go on from where it is.
      if (isOver == null) continue;
      if (epoch != _epoch) return false;
      final progress = _downloads[feed.name];
      if (progress != null) {
        if (isOver) {
          _downloads.remove(feed.name);
        } else {
          _downloads[feed.name] = DownloadProgress._(
            progress.records + page.records.length,
            page.total ?? progress.total,
          );
        }
        _notify(const _Change({}, entries: false));
      }
      if (!isOver) continue;
      run.isDone = true;
      if (_runs.length == feeds.length &&
          _runs.values.every((run) => run.isDone)) {
        _runs.clear();
      }
      return true;
    }
    return false;
  }

  /// How much of a download was saved before the app was started again.
  Future<int> _countLoaded(
    DataScope scope,
    SyncFeed feed,
    StoredCheckpoint start,
  ) => _guard(
    () => store.read((reader) async {
      if (start.isRebuilding) {
        return (await reader.staged(scope, feed.name)).length;
      }
      var count = 0;
      for (final name in feed.collections) {
        for (final record in await reader.records(scope, name)) {
          if (record.accepted != null) count++;
        }
      }
      return count;
    }),
  );

  /// Saves a page and its cursor together. Returns whether the feed is read up
  /// to its end, or `null` if the page does not follow what is saved.
  Future<bool?> _takePage(
    _Work work,
    SyncFeed feed,
    StoredCheckpoint? start,
    bool isOutdated,
    PullPage page,
    Set<String> known,
  ) async {
    final scope = work.scope;
    if (await work.store.checkpoint(scope, feed.name) != start) return null;
    if (page.isExpired) {
      await work.store.clearStaged(scope, feed.name);
      await work.store.putCheckpoint(
        scope,
        feed.name,
        StoredCheckpoint(
          version: feed.version,
          isRebuilding: true,
          pulledAt: start?.pulledAt,
        ),
      );
      work.events.add((
        DataEventKind.syncRebuildStarted,
        feed.name,
        null,
        null,
      ));
      return false;
    }
    if (isOutdated) await work.store.clearStaged(scope, feed.name);
    // The first copy is shown as it arrives. A later one replaces the old
    // records only when it is complete.
    final isRebuilding = isOutdated || (start?.isRebuilding ?? false);
    work._rebuilding[feed.name] = false;
    for (final record in page.records) {
      if (!isRebuilding) {
        await work.take(record);
        continue;
      }
      final collection = _collections[record.ref.collection];
      if (collection == null) continue;
      final data = _Work._encode(record.data);
      try {
        if (data != null) collection._decode(data);
      } on Object catch (error) {
        throw DataFormatFailure(cause: error);
      }
      await work.stage(feed, record.ref, data, record.revision);
      // It has the effect of a write that is shown on top of the old copy. Both
      // change together, so that nothing counts twice.
      for (final id in {...record.writes, ...record.effectsOf}) {
        if ((await work.entry(id))?._shows ?? false) {
          await work.take(record);
          break;
        }
      }
    }
    final isOver = !page.hasMore;
    if (isRebuilding && isOver) await work.finishRebuild(feed);
    if (isOver) await work.coverAll(feed, known);
    await work.store.putCheckpoint(
      scope,
      feed.name,
      StoredCheckpoint(
        version: feed.version,
        cursor: page.cursor,
        isRebuilding: isRebuilding && !isOver,
        pulledAt: isOver ? work.now : start?.pulledAt,
      ),
    );
    return isOver;
  }

  Future<PullPage> _loadPage(SyncFeed feed, String? cursor) => _ask(
    policy.pullTimeout,
    (context) => backend.pull!(feed.name, cursor, context),
  );

  // The store.

  /// Runs [action] as one transaction, then tells everyone who is concerned.
  Future<R> _write<R>(
    DataScope scope,
    Future<R> Function(_Work work) action, {
    bool wakes = true,
  }) async {
    late _Work work;
    final result = await _guard(
      () => store.write((writer) async {
        work = _Work(this, scope, writer, _now);
        final result = await action(work);
        await work.finish();
        return result;
      }),
    );
    for (final (kind, label, id, reason) in work.events) {
      _link.emit(kind, label: label, trace: _traceOf(kind, id), reason: reason);
    }
    if (_isClosed || scope != client.scope) return result;
    if (work.outdatedTags.isNotEmpty) client.invalidateTags(work.outdatedTags);
    if (work.changed.isNotEmpty || work.entriesChanged) {
      _changes.add(_Change(work.changed, entries: work.entriesChanged));
    }
    if (wakes) _wake();
    return result;
  }

  Future<R> _read<R>(
    Future<R> Function(SyncReader reader, DataScope scope) action,
  ) {
    _checkOpen();
    final scope = client.scope;
    return _guard(() => store.read((reader) => action(reader, scope)));
  }

  /// Marks errors of the app's own functions, so that they are not taken for
  /// problems of the store.
  static R _ofApp<R>(R Function() action) {
    try {
      return action();
    } on DataFailure {
      rethrow;
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(_AppError(error, stack), stack);
    }
  }

  /// Numbers of open writes, which connect their diagnostic events.
  final Map<String, int> _traces = {};

  int? _traceOf(DataEventKind kind, String? id) {
    if (id == null) return null;
    final isOver =
        kind == DataEventKind.syncConfirmed ||
        kind == DataEventKind.syncRejected;
    return isOver
        ? _traces.remove(id) ?? _link.newTrace()
        : _traces[id] ??= _link.newTrace();
  }

  @override
  Future<Inspection> inspect() async {
    final status = await this.status();
    final stopped = await _read(
      (reader, scope) => _outbox(reader, scope, {
        OutboxStatus.conflict,
        OutboxStatus.uncertain,
        OutboxStatus.rejected,
      }),
    );
    int ago(DateTime time) => _now.difference(time).inMilliseconds;
    return Inspection(
      'sync',
      facts: {
        for (final MapEntry(:key, :value) in status.counts.entries)
          key.name: value,
        'isSyncing': status.isSyncing,
        'needsSignIn': status.needsSignIn,
        'problem': ?status.failure?.reason,
        if (status.oldestAt case final time?) 'oldestWaitingMs': ago(time),
        if (status.pulledAt case final time?) 'readChangesAgoMs': ago(time),
      },
      items: [
        for (final entry in stopped.take(100))
          {
            'label': entry.operations.length == 1
                ? entry.operations.single.name
                : 'group',
            'status': entry.status.name,
            'attempts': entry.attempts,
            'ageMs': ago(entry.createdAt),
          },
      ],
    );
  }

  /// Turns what a store throws into a [StorageFailure].
  Future<R> _guard<R>(Future<R> Function() action) async {
    _using++;
    try {
      return await action();
    } on DataFailure {
      rethrow;
    } on _AppError catch (error) {
      Error.throwWithStackTrace(error.error, error.stack);
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(StorageFailure(cause: error), stack);
    } finally {
      _using--;
      if (_using == 0) {
        _unused?.complete();
        _unused = null;
      }
    }
  }

  Stream<R> _watch<R>(
    bool Function(_Change change) concerns,
    Future<R> Function(SyncReader reader, DataScope scope) read,
  ) {
    late final StreamController<R> controller;
    StreamSubscription<_Change>? changes;
    var isOutdated = false;
    var isReading = false;

    Future<void> refresh() async {
      isOutdated = true;
      if (isReading || controller.isPaused) return;
      isReading = true;
      while (isOutdated && !controller.isClosed && !controller.isPaused) {
        isOutdated = false;
        final epoch = _epoch;
        try {
          final value = await _read(read);
          if (controller.isClosed) break;
          if (epoch != _epoch || controller.isPaused) {
            isOutdated = true;
            continue;
          }
          controller.add(value);
        } on DataFailure catch (failure, stack) {
          if (!controller.isClosed) controller.addError(failure, stack);
        }
      }
      isReading = false;
    }

    controller = StreamController(
      onListen: () {
        if (_isClosed) {
          controller.addError(const ClosedFailure());
          unawaited(controller.close());
          return;
        }
        changes = _changes.stream.listen((change) {
          final end = change.end;
          if (end != null) {
            unawaited(changes?.cancel());
            controller.addError(end);
            unawaited(controller.close());
          } else if (concerns(change)) {
            unawaited(refresh());
          }
        });
        unawaited(refresh());
      },
      onResume: () {
        if (isOutdated) unawaited(refresh());
      },
      onCancel: () => changes?.cancel(),
    );
    return controller.stream;
  }
}

/// Says what a transaction changed.
final class _Change {
  const _Change(this.records, {required this.entries}) : end = null;

  const _Change.ended(DataFailure this.end)
    : records = const {},
      entries = false;

  final Set<RecordRef> records;
  final bool entries;
  final DataFailure? end;
}

/// An error of the app's own functions, on its way through a transaction.
final class _AppError implements Exception {
  const _AppError(this.error, this.stack);

  final Object error;
  final StackTrace stack;
}

/// Reading a feed up to its end.
final class _PullRun {
  _PullRun(this.known);

  /// Entries that the server had accepted when it began.
  final Set<String> known;
  bool isDone = false;

  /// Whether the server refused a cursor. A second time is an error, so that
  /// downloads do not follow each other without a pause.
  bool wasExpired = false;
}

/// Waits longer after each failure in a row.
final class _Pause {
  _Pause(this.engine);

  final SyncEngine engine;
  int _failures = 0;
  Duration? _until;

  /// How long to wait. It can be negative until [checkTime] is called.
  Duration? get left {
    final until = _until;
    return until == null ? null : until - engine._link.clock.elapsed();
  }

  bool get isActive => _until != null;

  /// Ends the wait if its time is over. The next one is still longer.
  void checkTime() {
    if ((left ?? Duration.zero) <= Duration.zero) _until = null;
  }

  void extend(Duration? retryAfter) {
    _failures++;
    _until =
        engine._link.clock.elapsed() + engine._delay(_failures, retryAfter);
  }

  void reset() {
    _failures = 0;
    _until = null;
  }
}

/// Lets a query show synchronized records.
final class _CollectionOwner<T> implements RecordOwner<List<SyncRecord<T>>> {
  _CollectionOwner(this.engine, this.collection);

  final SyncEngine engine;
  final SyncCollection<T> collection;

  @override
  Future<DataValue<List<SyncRecord<T>>>> read(DataScope scope) => engine._guard(
    () => engine.store.read((reader) async {
      final records = await SyncEngine._all(reader, scope, collection);
      final feed = engine._feeds[collection.name];
      final isLoaded =
          feed == null ||
          (await reader.checkpoint(scope, feed.name))?.pulledAt != null;
      // An empty list is shown only when the server said so.
      return records.isEmpty && !isLoaded ? const Absent() : Present(records);
    }),
  );

  /// The engine has saved them already.
  @override
  Future<void> save(DataScope scope, List<SyncRecord<T>> value) =>
      Future.value();

  @override
  Stream<void> changes(DataScope scope) => engine._changes.stream.where(
    (change) => change.records.any((ref) => ref.collection == collection.name),
  );
}
