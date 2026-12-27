part of 'client.dart';

/// Describes a write.
///
/// Writes with equal input are never combined. A write whose effect is unknown
/// is not sent again, unless [safeToRepeat] says the server ignores repeats.
final class DataMutation<I, R> {
  /// Creates a write.
  const DataMutation({
    required this.send,
    this.safeToRepeat = false,
    this.lane,
    this.invalidatesTags = const {},
    this.invalidatesKeys,
    this.edits,
    this.results,
    this.timeout = const Duration(seconds: 30),
    this.retry = const RetryPolicy(),
    this.label,
  });

  /// Sends the write. Throw a [SourceFailure] to say what went wrong, so that a
  /// write that had no effect can be told apart from one that may have.
  final FutureOr<R> Function(I input, MutationContext context) send;

  /// Whether the server ignores a repeated [MutationContext.operationId].
  ///
  /// Set this only if your server stores the ID together with the change.
  final bool safeToRepeat;

  /// Writes in the same lane are sent one at a time, in order. Return the ID of
  /// the item being changed to keep its changes in order.
  final String Function(I input)? lane;

  /// Queries with any of these tags are out of date after the write.
  final Set<String> invalidatesTags;

  /// Keys that are out of date after the write, with every key that starts with
  /// them.
  final List<QueryKey> Function(I input)? invalidatesKeys;

  /// What to show before the server answers.
  ///
  /// The changes are taken back if the write has no effect, without disturbing
  /// later ones. If it is confirmed they stay, and a [QueryEdit]'s query loads
  /// again. If the outcome is uncertain they stay until a new load shows what
  /// happened.
  ///
  /// Changes can run again on newer data, so set values instead of adding to
  /// them. Use a [lane] for changes to the same item.
  final List<LocalEdit> Function(I input)? edits;

  /// Turns the server's answer into the accepted data. It replaces [edits] that
  /// change the same query or record, which then does not have to load again.
  final List<LocalEdit> Function(R result, I input)? results;

  /// The most time the write can take, including waiting for its turn and
  /// retries. Time spent behind others in its [lane] does not count.
  final Duration timeout;

  /// When a failed write is sent again, if that is safe.
  final RetryPolicy retry;

  /// A name for diagnostic events. Use a constant without private data.
  final String? label;
}

/// Where a write is.
enum MutationStatus {
  /// Waiting for its turn. It can still be cancelled.
  waiting,

  /// Being sent.
  sending,

  /// Done. See [MutationHandle.outcome].
  done,
}

/// How a write ended.
sealed class MutationOutcome<R> {
  const MutationOutcome();
}

/// The server confirmed the write.
final class MutationConfirmed<R> extends MutationOutcome<R> {
  const MutationConfirmed._(this.value);

  /// What the server returned.
  final R value;
}

/// The write had no effect.
final class MutationRejected<R> extends MutationOutcome<R> {
  const MutationRejected._(this.failure);

  /// Why.
  final DataFailure failure;
}

/// The write may or may not have had an effect.
///
/// Check with the server before trying again. Do not tell the user that it
/// failed.
final class MutationUncertain<R> extends MutationOutcome<R> {
  const MutationUncertain._(this.failure);

  /// What prevented an answer.
  final DataFailure failure;
}

/// The write was cancelled before it had any effect.
final class MutationCancelled<R> extends MutationOutcome<R> {
  const MutationCancelled._();
}

/// Follows one write.
final class MutationHandle<R> {
  MutationHandle._(this._run);

  final _MutationRun<Object?, R> _run;

  /// Identifies the write. It is the ID the server receives.
  String get id => _run.id;

  /// Where the write is now.
  MutationStatus get status => _run.status;

  /// How the write ended. This future never fails.
  Future<MutationOutcome<R>> get outcome => _run.outcome.future;

  /// Cancels the write if it cannot have had an effect yet. Returns whether it
  /// was cancelled.
  bool cancel() => _run.cancel();
}

final class _MutationRun<I, R> implements _ScopedWork {
  _MutationRun(
    this.client,
    this.session,
    this.mutation,
    this.input,
    this.id,
    this.lane,
    this.keys,
  );

  final DataClient client;
  final _Session session;
  final DataMutation<I, R> mutation;
  final I input;
  final String id;
  final String? lane;
  final List<QueryKey> keys;
  final Completer<MutationOutcome<R>> outcome = Completer();
  _Execution<R>? execution;
  List<LocalEdit> _edits = const [];

  /// Edited queries that have to load again.
  List<QueryKey> _edited = const [];

  /// Whether an earlier try may have reached the server.
  bool _maybeApplied = false;

  MutationStatus get status {
    if (outcome.isCompleted) return MutationStatus.done;
    return execution?.sending ?? false
        ? MutationStatus.sending
        : MutationStatus.waiting;
  }

  void start() {
    final started = _Execution<R>(
      client: client,
      session: session,
      pool: client._writes,
      priority: RequestPriority.critical,
      timeout: mutation.timeout,
      retry: mutation.retry,
      operationId: id,
      call: (execution) => mutation.send(
        input,
        MutationContext(
          scope: session.scope,
          cancelSignal: execution.signal,
          operationId: id,
          attempt: execution.attempt,
        ),
      ),
      mayRetry: (failure) =>
          !failure.mayHaveBeenApplied || mutation.safeToRepeat,
      onAttemptFailed: (failure) {
        if (_mayHaveBeenApplied(failure)) _maybeApplied = true;
      },
      onAttempt: (waited) =>
          _emit(DataEventKind.mutationSent, duration: waited),
      onRetry: (failure) =>
          _emit(DataEventKind.mutationRetryScheduled, reason: failure.reason),
      onDone: (value) => _end(MutationConfirmed._(value)),
      onFailed: (failure, _) => _end(_judge(failure)),
      onLate: () => _emit(DataEventKind.lateResultDiscarded),
    );
    execution = started;
    _emit(DataEventKind.mutationStarted);
    started.start();
  }

  @override
  List<Map<String, Object>> describe() => [
    {
      'kind': 'write',
      ...execution?.describe(mutation.label) ??
          {'label': ?mutation.label, 'state': 'waiting for an earlier write'},
    },
  ];

  void _emit(DataEventKind kind, {Duration? duration, String? reason}) =>
      client._emit(
        kind,
        mutation.label,
        run: execution,
        duration: duration,
        reason: reason,
      );

  /// Shows the changes of this write. Throws what they throw.
  void _beginEdits() {
    final edits = mutation.edits?.call(input) ?? const <LocalEdit>[];
    final own = edits.whereType<QueryEdit<Object?>>().toList();
    final shared = edits.where((edit) => edit is! QueryEdit).toList();
    for (final edit in own) {
      edit._check(client, session);
    }
    if (shared.isNotEmpty) client._entities.begin(session.scope, id, shared);
    for (final edit in own) {
      edit._begin(session, id);
    }
    _edits = edits;
  }

  /// Ends the changes of this write, and applies what the server accepted.
  void _settleEdits(EditResult result, [List<LocalEdit> results = const []]) {
    if (_edits.isEmpty && results.isEmpty) return;
    final own = _edits.whereType<QueryEdit<Object?>>();
    final accepted = results.whereType<QueryEdit<Object?>>().toList();
    final replaced = {for (final edit in accepted) edit.query.key};
    for (final edit in own) {
      edit._settle(
        client,
        session,
        id,
        replaced.contains(edit.query.key) ? EditResult.rejected : result,
      );
    }
    for (final edit in accepted) {
      edit._commit(client, session, id);
    }
    _edited = result == EditResult.rejected
        ? const []
        : [
            for (final edit in own)
              if (!replaced.contains(edit.query.key)) edit.query.key,
          ];
    final shared = results.where((edit) => edit is! QueryEdit).toList();
    if (shared.isEmpty && !_edits.any((edit) => edit is! QueryEdit)) return;
    final host = client.config.entities;
    try {
      host?.settle(session.scope, id, result, shared);
    } on Object {
      // The write worked, so its edits hold even if its answer is unusable.
      host?.settle(session.scope, id, result, const []);
    }
  }

  List<LocalEdit> _readResults(R value) {
    try {
      return mutation.results?.call(value, input) ?? const [];
    } on Object {
      return const [];
    }
  }

  static bool _mayHaveBeenApplied(DataFailure failure) =>
      failure is! SourceFailure || failure.mayHaveBeenApplied;

  MutationOutcome<R> _judge(DataFailure failure) {
    // If repeats are safe, a refusal is the server's answer to every try.
    // Otherwise nothing said later can undo an earlier unknown.
    final refused = failure is RejectedFailure && mutation.safeToRepeat;
    return _maybeApplied && !refused
        ? MutationUncertain._(failure)
        : MutationRejected._(failure);
  }

  bool cancel() {
    if (outcome.isCompleted || _maybeApplied) return false;
    if (execution?.sending ?? false) return false;
    execution?.cancel();
    _end(MutationCancelled._());
    return true;
  }

  @override
  void detach(DataFailure reason) {
    if (outcome.isCompleted) return;
    final uncertain = _maybeApplied || (execution?.sending ?? false);
    // Stopping a write halfway would not undo it, so let it finish.
    execution?.cancel(signalWork: false);
    _settleEdits(uncertain ? EditResult.uncertain : EditResult.rejected);
    // Values that stay for a later visit may be out of date now.
    if (uncertain) _invalidateQueries();
    _end(
      uncertain ? MutationUncertain._(reason) : MutationRejected._(reason),
      detached: true,
    );
  }

  void _end(MutationOutcome<R> result, {bool detached = false}) {
    session.work.remove(this);
    final started = execution?.startedAt;
    _emit(
      switch (result) {
        MutationConfirmed() => DataEventKind.mutationConfirmed,
        MutationRejected() => DataEventKind.mutationRejected,
        MutationUncertain() => DataEventKind.mutationUncertain,
        MutationCancelled() => DataEventKind.mutationCancelled,
      },
      duration: started == null ? null : client._clock.elapsed() - started,
      reason: switch (result) {
        MutationRejected(:final failure) ||
        MutationUncertain(:final failure) => failure.reason,
        _ => null,
      },
    );
    if (!detached) {
      switch (result) {
        case MutationConfirmed(:final value):
          _settleEdits(EditResult.confirmed, _readResults(value));
        case MutationUncertain():
          _settleEdits(EditResult.uncertain);
        case MutationRejected() || MutationCancelled():
          _settleEdits(EditResult.rejected);
      }
      // Before the caller hears about it, so its next read is not outdated.
      if (result is MutationConfirmed<R> || result is MutationUncertain<R>) {
        _invalidateQueries();
      }
      _advanceLane();
    }
    outcome.complete(result);
  }

  void _invalidateQueries() {
    final tags = mutation.invalidatesTags;
    final disk = client._disk;
    if (disk != null) {
      if (tags.isNotEmpty) disk.invalidate(session.scope, TagSelection(tags));
      for (final key in keys) {
        disk.invalidate(session.scope, KeySelection(key, exact: false));
      }
      for (final key in _edited) {
        disk.invalidate(session.scope, KeySelection(key));
      }
    }
    client._invalidateWhere(
      session,
      (entry) =>
          entry.tags.any(tags.contains) ||
          keys.any(entry.query.key.startsWith) ||
          _edited.contains(entry.query.key),
    );
  }

  void _advanceLane() {
    final name = lane;
    final queue = session.lanes[name];
    if (name == null || queue == null) return;
    final wasFirst = identical(queue.first, this);
    queue.remove(this);
    if (queue.isEmpty) {
      session.lanes.remove(name);
    } else if (wasFirst) {
      queue.first.start();
    }
  }
}
