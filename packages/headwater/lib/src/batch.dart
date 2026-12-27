part of 'client.dart';

/// Loads many items with one request.
///
/// Queries made with [query] that are needed at about the same time share a
/// call to [load]. Each item still has its own cached value, and one item's
/// failure does not affect the others.
///
/// ```dart
/// final prices = QueryBatch<String, Price>(
///   load: (context, ids) => api.prices(ids),
/// );
/// client.watch(prices.query(QueryKey(['price', id]), id));
/// ```
///
/// Create each batch once and reuse it.
final class QueryBatch<I, T> {
  /// Creates a batch.
  QueryBatch({
    required this.load,
    this.window = const Duration(milliseconds: 10),
    this.maxSize = 50,
    this.timeout = const Duration(seconds: 30),
    this.group,
    this.label,
  }) {
    if (maxSize < 1 || window.isNegative || timeout <= Duration.zero) {
      throw const ConfigurationFailure(
        'A batch needs a maxSize of at least 1, a window that is not negative '
        'and a timeout longer than zero.',
      );
    }
  }

  /// Loads the values for `items`, which has no duplicates.
  ///
  /// Return a [BatchItem] for each item. A missing item fails with a
  /// [RejectedFailure]. If this throws, every item fails.
  final FutureOr<Map<I, BatchItem<T>>> Function(
    QueryContext context,
    List<I> items,
  )
  load;

  /// How long to wait for more items after the first.
  final Duration window;

  /// The most items in one call.
  final int maxSize;

  /// The most time one call can take, including waiting for its turn.
  final Duration timeout;

  /// See [DataQuery.group].
  final String? group;

  /// A name for diagnostic events. Use a constant without private data.
  final String? label;

  /// Creates a query for one item.
  DataQuery<T> query(
    QueryKey key,
    I item, {
    QueryPolicy? policy,
    Set<String>? tags,
    ValueCodec<T>? codec,
    EntityShape<T>? entities,
  }) => DataQuery<T>._batched(
    key: key,
    batch: this,
    item: item,
    policy: policy,
    tags: tags,
    codec: codec,
    entities: entities,
    label: label,
  );

  // Called through a supertype, so the item type is restored here.
  Future<Map<Object?, BatchItem<T>>> _load(
    QueryContext context,
    List<Object?> items,
  ) async => await load(context, items.cast<I>().toList());
}

/// The outcome for one item of a [QueryBatch].
final class BatchItem<T> {
  /// The item was loaded.
  const BatchItem.value(T this._value) : _failure = null;

  /// The item could not be loaded.
  const BatchItem.failure(SourceFailure this._failure) : _value = null;

  final T? _value;
  final SourceFailure? _failure;
}

final class _BatchMember<T> {
  _BatchMember(this.item);

  final Object? item;
  final Completer<FetchResult<T>> completer = Completer<FetchResult<T>>();
}

/// One call to [QueryBatch.load], from its first item to its result.
final class _BatchRun<T> {
  _BatchRun(this.client, this.session, this.batch) {
    _window = client._schedule(batch.window, _send);
  }

  final DataClient client;
  final _Session session;
  final QueryBatch<Object?, T> batch;
  final List<_BatchMember<T>> members = [];
  RequestPriority priority = RequestPriority.background;
  Timer? _window;
  _Execution<Map<Object?, BatchItem<T>>>? _execution;

  static Future<FetchResult<T>> join<T>(
    _Execution<FetchResult<T>> execution,
    QueryBatch<Object?, T> batch,
    Object? item,
  ) {
    final session = execution.session;
    var run = session.batches[batch] as _BatchRun<T>?;
    if (run == null) {
      run = _BatchRun<T>(execution.client, session, batch);
      session.batches[batch] = run;
    }
    final member = _BatchMember<T>(item);
    run.members.add(member);
    run._promote(execution.priority);
    execution.onPromoted = run._promote;
    unawaited(execution.signal.whenCancelled.then((_) => run!._leave(member)));
    if (run.members.map((m) => m.item).toSet().length >= batch.maxSize) {
      run._send();
    }
    return member.completer.future;
  }

  void _promote(RequestPriority other) {
    if (other.index >= priority.index) return;
    priority = other;
    _execution?.promote(other);
  }

  void _leave(_BatchMember<T> member) {
    if (!members.remove(member)) return;
    member.completer.completeError(const CancelledFailure());
    if (members.isNotEmpty) return;
    _stopCollecting();
    _execution?.cancel();
  }

  void _stopCollecting() {
    _window?.cancel();
    _window = null;
    if (identical(session.batches[batch], this)) session.batches.remove(batch);
  }

  void _send() {
    _stopCollecting();
    final items = members.map((m) => m.item).toSet().toList();
    _execution = _Execution(
      client: client,
      session: session,
      pool: client._reads,
      priority: priority,
      group: batch.group,
      timeout: batch.timeout,
      // Members retry on their own, so only failed items are asked for again.
      retry: const RetryPolicy.none(),
      call: (execution) => batch._load(
        QueryContext(
          scope: session.scope,
          cancelSignal: execution.signal,
          operationId: execution.operationId,
          attempt: execution.attempt,
          timeLeft: execution.timeLeft,
        ),
        items,
      ),
      onDone: (results) {
        for (final member in _takeMembers()) {
          final result = results[member.item];
          final failure = result == null
              ? const RejectedFailure()
              : result._failure;
          failure == null
              ? member.completer.complete(Fetched(result!._value as T))
              : member.completer.completeError(failure);
        }
      },
      onFailed: (failure, stack) {
        for (final member in _takeMembers()) {
          member.completer.completeError(failure, stack);
        }
      },
    )..start();
  }

  List<_BatchMember<T>> _takeMembers() {
    final taken = members.toList();
    members.clear();
    return taken;
  }
}
