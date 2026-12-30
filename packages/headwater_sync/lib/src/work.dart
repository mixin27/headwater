part of 'engine.dart';

/// Changes in one transaction of the store.
///
/// Every change of accepted data or of the outbox goes through here, so that
/// what is shown always follows from the two.
final class _Work {
  _Work(this.engine, this.scope, this.store, this.now);

  final SyncEngine engine;
  final DataScope scope;
  final SyncWriter store;
  final DateTime now;

  /// Records to show again.
  final Set<RecordRef> touched = {};

  /// Records whose shown data changed.
  final Set<RecordRef> changed = {};
  bool entriesChanged = false;

  /// What to tell observers when the transaction is saved.
  /// The kind, label, entry and reason of what happened.
  final List<(DataEventKind, String?, String?, String?)> events = [];
  final Set<String> outdatedTags = {};

  final Map<String, List<RecordChange>?> _changes = {};
  final Map<String, bool> _rebuilding = {};

  /// Entries that were read or made, so that there is one object for each.
  final Map<String, OutboxEntry> _entries = {};

  /// For the records that were asked for, the entries that ever showed on them.
  final Map<RecordRef, List<OutboxEntry>> _entriesOn = {};

  Future<OutboxEntry?> entry(String id) async {
    final known = _entries[id];
    if (known != null) return known;
    final stored = await store.entry(scope, id);
    return stored == null ? null : load(stored);
  }

  OutboxEntry load(StoredEntry stored) =>
      _entries[stored.id] ??= OutboxEntry._from(stored);

  /// Returns the entries whose changes lie over [ref], in order.
  Future<List<OutboxEntry>> entriesOn(RecordRef ref) async {
    final all = _entriesOn[ref] ??= [
      for (final stored in await store.entriesOn(scope, ref)) load(stored),
    ];
    return [
      for (final entry in all)
        if (entry._shows && entry._records.contains(ref)) entry,
    ];
  }

  Future<void> save(OutboxEntry entry) {
    entriesChanged = true;
    _entries[entry.id] = entry;
    for (final ref in entry._records) {
      final all = _entriesOn[ref];
      if (all == null || all.contains(entry)) continue;
      final next = all.indexWhere((e) => e._sequence > entry._sequence);
      all.insert(next < 0 ? all.length : next, entry);
    }
    return store.putEntry(scope, entry._toStored());
  }

  void event(DataEventKind kind, OutboxEntry entry, [String? reason]) =>
      events.add((
        kind,
        entry._calls.length == 1 ? entry._calls.single.name : 'group',
        entry.id,
        reason,
      ));

  /// The changes of an entry, or `null` if this app cannot read it.
  List<RecordChange>? changesOf(OutboxEntry entry) =>
      _changes.putIfAbsent(entry.id, () {
        try {
          return [
            for (final call in entry._calls)
              ...engine._operations[call.name]!._changes(
                call.input,
                call.version,
              ),
          ];
        } on Object {
          return null;
        }
      });

  bool canRead(OutboxEntry entry) => changesOf(entry) != null;

  Iterable<RecordChange> _changesOn(OutboxEntry entry, RecordRef ref) =>
      (changesOf(entry) ?? const []).where((change) => change.ref == ref);

  // Adding and answering writes.

  Future<OutboxEntry> add(
    String id,
    List<SyncCall<Object?>> calls,
    Set<String> after, {
    int? sequence,
  }) async {
    final operations = [
      for (final call in calls) engine._operationOf(call.operation),
    ];
    final saved = <_SavedCall>[];
    for (final call in calls) {
      final own = SyncEngine._ofApp(call._save);
      saved.add(await _assignIds(own) ?? own);
    }
    final entry = OutboxEntry._(
      id: id,
      sequence: sequence ?? await store.lastSequence(scope) + 1,
      calls: saved,
      records: const {},
      createdAt: now,
      inOrder: operations.any((operation) => operation.inOrder),
      after: after,
    );
    final changes = [
      for (final (i, call) in saved.indexed)
        ...SyncEngine._ofApp(
          () => operations[i]._changes(call.input, call.version),
        ),
    ];
    entry._records = {for (final change in changes) change.ref};
    final checked = {
      for (final (i, call) in saved.indexed)
        if (operations[i].checksRevision)
          for (final change in operations[i]._changes(call.input, call.version))
            change.ref,
    };
    for (final ref in entry._records) {
      final collection = engine._collectionOf(ref);
      final record = await store.record(scope, ref);
      if (checked.contains(ref)) {
        entry._bases[ref] = await _baseFor(entry, ref, record);
      }
      final own = changes.where((change) => change.ref == ref);
      // Only the new entry is laid on top, and it must fit what is shown.
      await _show(
        record ?? StoredRecord(ref),
        SyncEngine._ofApp(
          () => collection._replay(record?.shown, own, mustFit: true),
        ),
        isPending: true,
      );
    }
    await save(entry);
    return entry;
  }

  /// What a new edit is based on. If an earlier one that is still open starts
  /// from the same revision, they are in one line.
  Future<_Base> _baseFor(
    OutboxEntry entry,
    RecordRef ref,
    StoredRecord? record,
  ) async {
    final revision = record?.revision;
    for (final other in await entriesOn(ref)) {
      if (other._sequence >= entry._sequence) break;
      final base = other._bases[ref];
      if (base == null || !other._status.isOpen) continue;
      if (base.revision != revision) break;
      return _Base._moved(revision, record?.accepted, base.madeOn);
    }
    return _Base(revision, record?.accepted);
  }

  /// Ends an entry that the server accepted.
  Future<void> confirm(
    OutboxEntry entry, {
    List<RemoteRecord> records = const [],
    Map<RecordRef, String> ids = const {},
    Set<String> known = const {},
    bool isEffectPending = false,
  }) async {
    for (final MapEntry(key: ref, value: id) in ids.entries) {
      await store.putAssignedId(scope, ref, id);
    }
    entry
      .._become(OutboxStatus.confirmed, now)
      .._awaitedUntil = isEffectPending
          ? now.add(engine.policy.maxEffectDelay)
          : null
      .._failureCode = null;
    if (ids.isNotEmpty) await _renameIn(entry);
    await save(entry);
    event(DataEventKind.syncConfirmed, entry);
    for (final call in entry._calls) {
      outdatedTags.addAll(
        engine._operations[call.name]?.invalidatesTags ?? const {},
      );
    }
    for (final ref in ids.keys) {
      for (final other in await entriesOn(ref)) {
        if (other.id == entry.id || !other._isUnsent) continue;
        await _renameIn(other);
        await save(other);
      }
      touched.add(ref);
    }
    final covers = {...known, if (!isEffectPending) entry.id};
    for (final record in records) {
      await take(record, covers: covers);
    }
    await _passBases(entry, isApplied: true, records: records);
    await _foldUnpulled(entry.id);
  }

  /// Keeps the result of an accepted write whose records no feed brings.
  Future<void> _foldUnpulled(String id) async {
    final entry = (await this.entry(id))!;
    for (final ref in entry._records) {
      if (entry._covered.contains(ref) || engine._feedOf(ref) != null) continue;
      final collection = engine._collections[ref.collection];
      if (collection != null) {
        final record = await store.record(scope, ref);
        await _accept(
          ref,
          collection._replay(record?.accepted, _changesOn(entry, ref)),
          record?.revision,
          record,
        );
      }
      entry._covered.add(ref);
    }
    await _saveCovered(entry);
  }

  /// Tells later edits that the effect of [entry] is not a change by someone
  /// else. They were made with it on screen.
  ///
  /// If the server compared revisions for [entry], then nobody else's change is
  /// in between, and they can go on from its result. Only the next one in line
  /// has to know. It passes that on when it ends, so a long line of edits stays
  /// fast. Without a result, the server still has to compare, and only the data
  /// for merging changes.
  Future<void> _passBases(
    OutboxEntry entry, {
    required bool isApplied,
    List<RemoteRecord> records = const [],
  }) async {
    final results = {for (final record in records) record.ref: record};
    for (final ref in entry._records) {
      final collection = engine._collections[ref.collection];
      if (collection == null) continue;
      final own = (changesOf(entry) ?? const []).where((c) => c.ref == ref);
      final base = entry._bases[ref];
      final result =
          results[ref] ?? (isApplied ? await _resultOf(entry, ref) : null);
      var isPassedOn = false;
      for (final other in await entriesOn(ref)) {
        final old = other._bases[ref];
        if (other._sequence <= entry._sequence || old == null) continue;
        final isUnsent = base != null && other._isUnsent;
        var next = old;
        if (isUnsent && old.madeOn == base.madeOn) {
          if (isPassedOn) continue;
          if (result != null) {
            next = _Base._moved(
              result.revision,
              _encode(result.data),
              old.madeOn,
            );
          } else if ((base.revision ?? 0) > (old.revision ?? 0)) {
            next = base;
          }
          isPassedOn = other._inOrder && (result != null || !isApplied);
        } else if (isUnsent &&
            result != null &&
            old.revision == result.revision) {
          // It was made after the effect arrived, but before the answer did.
          next = _Base._moved(old.revision, old.data, base.madeOn);
          isPassedOn |= other._inOrder;
        }
        if (isApplied && (identical(next, old) || identical(next, base))) {
          next = _Base._moved(
            next.revision,
            collection._replay(next.data, own),
            old.madeOn,
          );
        }
        if (identical(next, old)) continue;
        other._bases[ref] = next;
        await save(other);
      }
    }
  }

  /// What [entry] made of [ref], if its answer was lost but its effect arrived
  /// in another way. Only the very next revision is sure to have no change by
  /// someone else.
  Future<RemoteRecord?> _resultOf(OutboxEntry entry, RecordRef ref) async {
    final base = entry._bases[ref];
    if (base == null || !entry._covered.contains(ref)) return null;
    final record = await store.record(scope, ref);
    final revision = record?.revision;
    if (record == null || revision != (base.revision ?? 0) + 1) return null;
    final data = OutboxEntry._json(record.accepted);
    return data == null
        ? RemoteRecord.removed(ref, revision: revision)
        : RemoteRecord(ref, data, revision: revision);
  }

  Future<void> reject(OutboxEntry entry, String code) async {
    entry
      .._become(OutboxStatus.rejected, now)
      .._failureCode = code
      .._shows = false;
    touched.addAll(entry._records);
    await save(entry);
    await _passBases(entry, isApplied: false);
    event(DataEventKind.syncRejected, entry);
    await _rejectAfter(entry.id);
  }

  /// Refuses what depends on a write that will have no effect.
  Future<void> _rejectAfter(String id) async {
    for (final stored in await store.entriesAfter(scope, id)) {
      if (stored.status == OutboxStatus.waiting) {
        await reject(load(stored), SyncEngine.missingWrite);
      }
    }
  }

  Future<void> discard(OutboxEntry entry) async {
    entry
      .._become(OutboxStatus.discarded, now)
      .._shows = false;
    touched.addAll(entry._records);
    await save(entry);
    await _passBases(entry, isApplied: false);
    await _rejectAfter(entry.id);
  }

  Future<void> meetConflict(
    OutboxEntry entry,
    List<RemoteRecord> records,
    Set<String> known,
  ) async {
    for (final record in records) {
      await take(record, covers: known);
    }
    final theirs = {
      for (final record in records)
        record.ref: _Base(record.revision, _encode(record.data)),
    };
    entry
      .._become(OutboxStatus.conflict, now)
      .._theirs = theirs;
    await save(entry);
    event(DataEventKind.syncConflict, entry);
    if (entry._calls.length > 1 ||
        entry._resolutions >= engine.policy.maxResolutions) {
      return;
    }
    final call = entry._calls.single;
    switch (engine._operations[call.name]!.onConflict) {
      case OnConflict.ask:
        break;
      case OnConflict.keepTheirs:
        await discard(entry);
      case OnConflict.keepMine:
        if (theirs.values.every((base) => base.data != null)) {
          await keepMine(entry);
        }
      case OnConflict.mergeFields:
        if (_canMerge(entry, call)) await keepMine(entry);
    }
  }

  /// Whether the other change left the fields of this edit alone.
  static bool _canMerge(OutboxEntry entry, _SavedCall call) {
    final edit = RecordEdit._fromJson(call.input);
    for (final MapEntry(key: ref, value: theirs) in entry._theirs.entries) {
      final base = OutboxEntry._json(entry._bases[ref]?.data);
      final current = OutboxEntry._json(theirs.data);
      if (base == null || current == null) return false;
      if (edit.kind != RecordEditKind.change) return false;
      for (final MapEntry(:key, :value) in edit.fields.entries) {
        if (!_sameJson(base[key], current[key]) &&
            !_sameJson(value, current[key])) {
          return false;
        }
      }
    }
    return true;
  }

  /// Sends the same intent again, based on what the server has now.
  Future<OutboxEntry> keepMine(OutboxEntry entry) async {
    final next =
        OutboxEntry._(
            id: engine._link.newId(),
            sequence: entry._sequence,
            calls: entry._calls,
            records: entry._records,
            createdAt: entry.createdAt,
            inOrder: entry._inOrder,
            after: entry._after,
          )
          .._bases = {...entry._bases, ...entry._theirs}
          .._resolutions = entry._resolutions + 1;
    await _succeed(entry, next);
    await save(next);
    touched.addAll(next._records);
    return next;
  }

  /// Marks [entry] as replaced by [next]. What waited for it now waits for
  /// [next].
  Future<void> _succeed(OutboxEntry entry, OutboxEntry next) async {
    entry
      .._become(OutboxStatus.replaced, now)
      .._replacedBy = next.id
      .._shows = false;
    touched.addAll(entry._records);
    await save(entry);
    await _passBases(entry, isApplied: false);
    for (final stored in await store.entriesAfter(scope, entry.id)) {
      if (stored.status == OutboxStatus.confirmed) continue;
      final other = load(stored);
      other._after = {...other._after.where((id) => id != entry.id), next.id};
      await save(other);
    }
  }

  /// Makes a new entry in place of a refused or conflicting one.
  Future<OutboxEntry> replace(
    OutboxEntry entry,
    List<SyncCall<Object?>> calls,
  ) async {
    final isConflict = entry._status == OutboxStatus.conflict;
    // Take the old one away first, so that the new one is laid over the rest.
    entry
      .._become(OutboxStatus.replaced, now)
      .._shows = false;
    await save(entry);
    touched.addAll(entry._records);
    await showTouched();
    final next = await add(
      engine._link.newId(),
      calls,
      entry._after,
      sequence: isConflict ? entry._sequence : null,
    );
    // Later entries can lie above it.
    touched.addAll(next._records);
    await _succeed(entry, next);
    return next;
  }

  // Accepted data.

  /// Takes a record from the server, unless something newer is known.
  ///
  /// It has the effect of the entries in [covers], because the server accepted
  /// them before it was asked.
  Future<void> take(
    RemoteRecord remote, {
    Set<String> covers = const {},
  }) async {
    final ref = remote.ref;
    final collection = engine._collections[ref.collection];
    // Written by a newer version of the app or server.
    if (collection == null) return;
    final data = _encode(remote.data);
    try {
      if (data != null) collection._decode(data);
    } on Object catch (error) {
      throw DataFormatFailure(cause: error);
    }
    final record = await store.record(scope, ref);
    if (_isNewer(remote.revision, record?.revision)) {
      await _accept(ref, data, remote.revision ?? record?.revision, record);
    }
    final feed = engine._feedOf(ref);
    if (feed != null && await _isRebuilding(feed)) {
      await stage(feed, ref, data, remote.revision);
    }
    for (final id in remote.effectsOf) {
      await _cover(id, {ref}, isPart: true);
    }
    for (final id in {...covers, ...remote.writes}) {
      await _cover(id, {ref}, isEcho: remote.writes.contains(id));
    }
  }

  static bool _isNewer(int? revision, int? known) =>
      revision == null || known == null || revision >= known;

  static String? _encode(Map<String, Object?>? data) =>
      data == null ? null : jsonEncode(data);

  Future<bool> _isRebuilding(SyncFeed feed) async => _rebuilding[feed.name] ??=
      (await store.checkpoint(scope, feed.name))?.isRebuilding ?? false;

  Future<void> stage(
    SyncFeed feed,
    RecordRef ref,
    String? data,
    int? revision,
  ) => store.stage(
    scope,
    feed.name,
    StoredRecord(ref, accepted: data, revision: revision),
  );

  Future<void> _accept(
    RecordRef ref,
    String? data,
    int? revision,
    StoredRecord? record,
  ) async {
    await store.putRecord(
      scope,
      StoredRecord(
        ref,
        accepted: data,
        revision: revision,
        shown: record?.shown,
        isPending: record?.isPending ?? false,
      ),
    );
    touched.add(ref);
  }

  /// Notes that the accepted [refs] have the effect of an entry.
  Future<void> _cover(
    String id,
    Set<RecordRef> refs, {
    bool isEcho = false,
    bool isPart = false,
  }) async {
    final entry = await this.entry(id);
    if (entry == null || !entry._shows) return;
    final own = refs.intersection(entry._records);
    if (own.isEmpty) return;
    entry._covered.addAll(own);
    if (isPart) entry._isInParts = true;
    touched.addAll(own);
    // The server has done it, even if its answer never came. An entry that is
    // being sent gets its answer soon.
    if (isEcho &&
        (entry._status == OutboxStatus.uncertain ||
            entry._status == OutboxStatus.waiting)) {
      await confirm(entry);
      return;
    }
    await _saveCovered(entry);
  }

  Future<void> _saveCovered(OutboxEntry entry) {
    if (entry._status == OutboxStatus.confirmed &&
        entry._covered.containsAll(entry._records)) {
      entry._shows = false;
    }
    return save(entry);
  }

  /// Notes that all records of [feed] were read after the server accepted the
  /// entries in [known].
  Future<void> coverAll(SyncFeed feed, Set<String> known) async {
    for (final id in known) {
      final entry = await this.entry(id);
      if (entry == null) continue;
      await _cover(id, {
        for (final ref in entry._records)
          if (feed.collections.contains(ref.collection)) ref,
      });
    }
  }

  /// Puts the collected copy of [feed] in place of its accepted records.
  Future<void> finishRebuild(SyncFeed feed) async {
    final staged = {
      for (final record in await store.staged(scope, feed.name))
        record.ref: record,
    };
    for (final collection in feed.collections) {
      for (final record in await store.records(scope, collection)) {
        if (record.accepted == null && record.revision == null) continue;
        if (staged.containsKey(record.ref)) continue;
        await _accept(record.ref, null, null, record);
      }
    }
    for (final record in staged.values) {
      final known = await store.record(scope, record.ref);
      if (_isNewer(record.revision, known?.revision)) {
        await _accept(record.ref, record.accepted, record.revision, known);
      }
    }
    await store.clearStaged(scope, feed.name);
  }

  // Assigned IDs.

  Future<_SavedCall?> _assignIds(_SavedCall call) async {
    final operation = engine._operations[call.name];
    if (operation == null || !operation._hasIds) return null;
    // Find out which IDs it uses, then look them up.
    final used = <RecordRef>{};
    operation._assignIds(call.input, call.version, (collection, id) {
      used.add(RecordRef(collection, id));
      return id;
    });
    final assigned = <RecordRef, String>{};
    for (final ref in used) {
      final id = await store.assignedId(scope, ref);
      if (id != null) assigned[ref] = id;
    }
    if (assigned.isEmpty) return null;
    final input = operation._assignIds(
      call.input,
      call.version,
      (collection, id) => assigned[RecordRef(collection, id)] ?? id,
    );
    return _SavedCall(call.name, operation.version, input!);
  }

  Future<void> _renameIn(OutboxEntry entry) async {
    if (!canRead(entry)) return;
    touched.addAll(entry._records);
    entry._calls = [
      for (final call in entry._calls) await _assignIds(call) ?? call,
    ];
    _changes.remove(entry.id);
    entry._records = {for (final change in changesOf(entry)!) change.ref};
    touched.addAll(entry._records);
    for (final ref in entry._bases.keys.toList()) {
      final id = await store.assignedId(scope, ref);
      if (id == null) continue;
      entry._bases[RecordRef(ref.collection, id)] = entry._bases.remove(ref)!;
    }
  }

  // What is shown.

  /// Works out again what is shown for every touched record, and tells the
  /// app's own tables.
  Future<void> showTouched() async {
    final refs = touched.toList();
    touched.clear();
    for (final ref in refs) {
      final collection = engine._collections[ref.collection];
      final record = await store.record(scope, ref) ?? StoredRecord(ref);
      if (collection == null) continue;
      final entries = [
        for (final entry in await entriesOn(ref))
          if (!entry._covered.contains(ref)) entry,
      ];
      final shown = collection._replay(
        record.accepted,
        entries.expand((entry) => _changesOn(entry, ref)),
      );
      await _show(record, shown, isPending: entries.isNotEmpty);
    }
  }

  final Map<RecordRef, String?> _toProject = {};

  Future<void> _show(
    StoredRecord record,
    String? shown, {
    required bool isPending,
  }) async {
    final ref = record.ref;
    if (shown == null &&
        !isPending &&
        record.accepted == null &&
        record.revision == null) {
      await store.removeRecord(scope, ref);
    } else {
      await store.putRecord(
        scope,
        StoredRecord(
          ref,
          accepted: record.accepted,
          revision: record.revision,
          shown: shown,
          isPending: isPending,
        ),
      );
    }
    changed.add(ref);
    if (shown != record.shown) _toProject[ref] = shown;
  }

  Future<void> finish() async {
    await showTouched();
    final byCollection = <String, Map<String, String?>>{};
    for (final MapEntry(key: ref, value: shown) in _toProject.entries) {
      (byCollection[ref.collection] ??= {})[ref.id] = shown;
    }
    for (final MapEntry(key: name, value: changes) in byCollection.entries) {
      await engine._collections[name]!._project(scope, changes);
    }
  }
}
