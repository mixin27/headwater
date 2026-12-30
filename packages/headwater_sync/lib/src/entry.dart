part of 'engine.dart';

/// An operation as it is saved and sent.
final class _SavedCall {
  const _SavedCall(this.name, this.version, this.input);

  factory _SavedCall.fromJson(Object? json) {
    final [name, version, input] = json! as List<Object?>;
    return _SavedCall(
      name! as String,
      version! as int,
      input! as Map<String, Object?>,
    );
  }

  final String name;
  final int version;
  final Map<String, Object?> input;

  Object? toJson() => [name, version, input];
}

/// The accepted state of a record at some point.
final class _Base {
  const _Base(this.revision, this.data) : madeOn = revision;

  const _Base._moved(this.revision, this.data, this.madeOn);

  final int? revision;

  /// The revision on which the first write of its line was made. Those with the
  /// same one were made on top of each other.
  final int? madeOn;

  /// JSON, or `null` if the record was not there.
  final String? data;
}

/// One operation of an [OutboxEntry].
final class OutboxOperation {
  const OutboxOperation._(this.name, this.version, this.input);

  /// The name of the [SyncOperation].
  final String name;

  /// The version of the format of [input].
  final int version;

  /// The input as JSON.
  final Map<String, Object?> input;
}

/// A write that is saved on this device.
///
/// It holds one operation, or a group that the server accepts or refuses as a
/// whole.
final class OutboxEntry {
  OutboxEntry._({
    required this.id,
    required int sequence,
    required List<_SavedCall> calls,
    required Set<RecordRef> records,
    required this.createdAt,
    required bool inOrder,
    Set<String> after = const {},
  }) : _sequence = sequence,
       _calls = calls,
       _records = records,
       _changedAt = createdAt,
       _inOrder = inOrder,
       _after = after;

  factory OutboxEntry._from(StoredEntry stored) {
    final body = jsonDecode(stored.body) as Map<String, Object?>;
    final code = body['code'] as String?;
    return OutboxEntry._(
        id: stored.id,
        sequence: stored.sequence,
        calls: _listOf(body['calls']).map(_SavedCall.fromJson).toList(),
        records: stored.records,
        createdAt: stored.createdAt,
        inOrder: stored.inOrder,
        after: stored.after,
      )
      .._status = stored.status
      .._changedAt = stored.changedAt
      .._shows = stored.shows
      .._nextTryAt = stored.nextTryAt
      .._lease = stored.lease
      .._leaseUntil = stored.leaseUntil
      .._bases = _basesFrom(body['bases'])
      .._theirs = _basesFrom(body['theirs'])
      .._covered = {
        for (final item in _listOf(body['covered']))
          if (item case [final String collection, final String id])
            RecordRef(collection, id),
      }
      .._attempts = body['attempts'] as int? ?? 0
      .._failures = body['failures'] as int? ?? 0
      .._sentAt = switch (body['sentAt']) {
        final int micros => DateTime.fromMicrosecondsSinceEpoch(
          micros,
          isUtc: true,
        ),
        _ => null,
      }
      .._maybeSent = body['maybeSent'] == true
      .._isInParts = body['inParts'] == true
      .._awaitedUntil = switch (body[_awaited]) {
        final int micros => DateTime.fromMicrosecondsSinceEpoch(
          micros,
          isUtc: true,
        ),
        _ => null,
      }
      .._failureCode = code
      .._resolutions = body['resolutions'] as int? ?? 0
      .._replacedBy = body['replacedBy'] as String?;
  }

  static List<Object?> _listOf(Object? json) => json as List<Object?>? ?? [];

  static Map<RecordRef, _Base> _basesFrom(Object? json) => {
    for (final item in _listOf(json))
      if (item case [
        final String collection,
        final String id,
        final int? revision,
        final String? data,
        final int? madeOn,
      ])
        RecordRef(collection, id): _Base._moved(revision, data, madeOn),
  };

  static List<Object?> _basesToJson(Map<RecordRef, _Base> bases) => [
    for (final MapEntry(key: ref, value: base) in bases.entries)
      [ref.collection, ref.id, base.revision, base.data, base.madeOn],
  ];

  /// Identifies the write. The server receives the same ID each time.
  final String id;

  /// When it was made, in UTC.
  final DateTime createdAt;

  final int _sequence;
  final bool _inOrder;
  List<_SavedCall> _calls;
  Set<RecordRef> _records;
  Set<String> _after;
  OutboxStatus _status = OutboxStatus.waiting;
  DateTime _changedAt;
  bool _shows = true;
  DateTime? _nextTryAt;
  String? _lease;
  DateTime? _leaseUntil;

  /// What the write was based on, for the records whose revision is checked.
  Map<RecordRef, _Base> _bases = {};

  /// What the server had when it reported a conflict.
  Map<RecordRef, _Base> _theirs = {};

  /// Records whose accepted data already has the effect of this write.
  Set<RecordRef> _covered = {};
  int _attempts = 0;

  /// How often the server failed in a way that normally repeats.
  int _failures = 0;
  DateTime? _sentAt;

  /// Whether an earlier try may have reached the server.
  bool _maybeSent = false;

  /// Whether a record had its effect without proof that the server has it all.
  bool _isInParts = false;

  /// Until when its effect may still arrive, after it was accepted.
  DateTime? _awaitedUntil;
  static const String _awaited = 'awaitedUntil';

  static DateTime? _awaitedUntilOf(StoredEntry entry) =>
      // Most entries wait for nothing, and there can be thousands.
      entry.body.contains('"$_awaited"')
      ? OutboxEntry._from(entry)._awaitedUntil
      : null;

  String? _failureCode;

  /// How often a conflict was settled without asking.
  int _resolutions = 0;
  String? _replacedBy;

  /// Where the write is.
  OutboxStatus get status => _status;

  /// What the server should do, in order.
  List<OutboxOperation> get operations => [
    for (final call in _calls)
      OutboxOperation._(call.name, call.version, call.input),
  ];

  /// The records it changes.
  Set<RecordRef> get records => Set.unmodifiable(_records);

  /// How often it was sent.
  int get attempts => _attempts;

  /// Why the server refused it, or why its outcome is not known. A code without
  /// private data.
  String? get failureCode => _failureCode;

  /// The entry that took its place.
  String? get replacedBy => _replacedBy;

  /// The revision of the record that the write was based on, for operations with
  /// [SyncOperation.checksRevision]. `null` if the server did not know the
  /// record, or gives no revisions.
  int? revisionOf(RecordRef ref) => _bases[ref]?.revision;

  /// What [revisionOf] returns, for all records whose revision the server has to
  /// compare.
  Map<RecordRef, int?> get checkedRevisions => {
    for (final MapEntry(key: ref, value: base) in _bases.entries)
      ref: base.revision,
  };

  /// The records as the server had them when it reported a conflict.
  List<RemoteRecord> get theirs => [
    for (final MapEntry(key: ref, value: base) in _theirs.entries)
      if (_json(base.data) case final data?)
        RemoteRecord(ref, data, revision: base.revision)
      else
        RemoteRecord.removed(ref, revision: base.revision),
  ];

  static Map<String, Object?>? _json(String? data) =>
      data == null ? null : jsonDecode(data) as Map<String, Object?>;

  bool get _isUnsent => _status == OutboxStatus.waiting && !_maybeSent;

  void _become(OutboxStatus status, DateTime now) {
    _status = status;
    _changedAt = now;
    _lease = null;
    _leaseUntil = null;
    _nextTryAt = null;
  }

  StoredEntry _toStored() => StoredEntry(
    id: id,
    sequence: _sequence,
    status: _status,
    records: _records,
    createdAt: createdAt,
    changedAt: _changedAt,
    shows: _shows,
    inOrder: _inOrder,
    after: _after,
    nextTryAt: _nextTryAt,
    lease: _lease,
    leaseUntil: _leaseUntil,
    body: jsonEncode({
      'calls': [for (final call in _calls) call.toJson()],
      if (_bases.isNotEmpty) 'bases': _basesToJson(_bases),
      if (_theirs.isNotEmpty) 'theirs': _basesToJson(_theirs),
      if (_covered.isNotEmpty)
        'covered': [
          for (final ref in _covered) [ref.collection, ref.id],
        ],
      if (_attempts > 0) 'attempts': _attempts,
      if (_failures > 0) 'failures': _failures,
      'sentAt': ?_sentAt?.microsecondsSinceEpoch,
      if (_maybeSent) 'maybeSent': true,
      if (_isInParts) 'inParts': true,
      _awaited: ?_awaitedUntil?.microsecondsSinceEpoch,
      'code': ?_failureCode,
      if (_resolutions > 0) 'resolutions': _resolutions,
      'replacedBy': ?_replacedBy,
    }),
  );
}
