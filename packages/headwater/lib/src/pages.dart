part of 'client.dart';

/// One page of a list.
final class DataPage<T, C extends Object> {
  /// Creates a page.
  const DataPage({required this.items, this.next, this.previous});

  /// The items, in the order to show them.
  final List<T> items;

  /// Loads the page after this one, or `null` at the end.
  final C? next;

  /// Loads the page before this one, or `null` at the start. Used only with
  /// [InfiniteDataQuery.fetchPrevious].
  final C? previous;

  /// Saves pages on disk as JSON. The cursors must be strings or numbers.
  static JsonValueCodec<DataPage<T, C>> jsonCodec<T, C extends Object>({
    required String schema,
    required Object? Function(T item) toJson,
    required T Function(Object? json) fromJson,
    int version = 1,
  }) => JsonValueCodec(
    schema: schema,
    version: version,
    toJson: (page) => {
      'items': [for (final item in page.items) toJson(item)],
      'next': page.next,
      'previous': page.previous,
    },
    fromJson: (json) {
      final page = json! as Map<String, Object?>;
      return DataPage(
        items: [for (final item in page['items']! as List) fromJson(item)],
        next: page['next'] as C?,
        previous: page['previous'] as C?,
      );
    },
  );
}

/// Describes a list that is loaded page by page.
///
/// Each page is cached like a query of its own, under a key that starts with
/// [key]. Invalidate all of them with `invalidate(key, exact: false)`.
final class InfiniteDataQuery<T, C extends Object> {
  /// Creates a paged query.
  const InfiniteDataQuery({
    required this.key,
    required this.fetchPage,
    required this.idOf,
    this.fetchPrevious,
    this.maxPages = 10,
    this.prefetchNext = false,
    this.policy,
    this.tags,
    this.codec,
    this.entities,
    this.group,
    this.label,
  });

  /// Identifies the list. Include every filter and the sort order.
  final QueryKey key;

  /// Loads the page at [DataPage.next] of another one. The cursor is `null` for
  /// the first page. It must be something a [QueryKey] can hold.
  final FutureOr<DataPage<T, C>> Function(QueryContext context, C? cursor)
  fetchPage;

  /// Loads the page at [DataPage.previous] of another one. Only needed if a list
  /// can start in the middle.
  final FutureOr<DataPage<T, C>> Function(QueryContext context, C cursor)?
  fetchPrevious;

  /// Returns the ID of an item. An item that is on two pages is shown once.
  final Object Function(T item) idOf;

  /// How many pages stay in memory. When there are more, the ones farthest from
  /// the last one loaded are removed, and load again when needed.
  final int maxPages;

  /// Whether to load one page ahead.
  final bool prefetchNext;

  /// How pages are read and kept. See [DataQuery.policy].
  final QueryPolicy? policy;

  /// See [DataQuery.tags].
  final Set<String>? tags;

  /// Saves pages on disk. See [DataPage.jsonCodec].
  final ValueCodec<DataPage<T, C>>? codec;

  /// Shares the items with other queries, such as `products.list`.
  final EntityShape<List<T>>? entities;

  /// See [DataQuery.group].
  final String? group;

  /// See [DataQuery.label].
  final String? label;

  DataQuery<DataPage<T, C>> _page(_PageAt<C> at) => DataQuery(
    key: key.append([at.isBackward ? 'before' : 'after', at.cursor]),
    fetcher: at.isBackward
        ? (context) => fetchPrevious!(context, at.cursor!)
        : (context) => fetchPage(context, at.cursor),
    policy: policy,
    tags: tags,
    codec: codec,
    entities: entities?.inside(
      (page) => page.items,
      (page, items) =>
          DataPage(items: items, next: page.next, previous: page.previous),
    ),
    group: group,
    label: label,
  );
}

/// Whether there is more in one direction.
enum PageEdgeStatus {
  /// There is another page.
  ready,

  /// The next page is loading.
  loading,

  /// The next page could not be loaded. Ask for it again to retry.
  failed,

  /// There is nothing more.
  end,
}

/// One end of the loaded part of a list.
final class PageEdge {
  /// Creates an edge.
  const PageEdge(this.status, [this.failure]);

  /// What is beyond this edge.
  final PageEdgeStatus status;

  /// Why the page beyond it could not be loaded, or why the list ends early.
  final DataFailure? failure;

  @override
  bool operator ==(Object other) =>
      other is PageEdge && other.status == status && other.failure == failure;

  @override
  int get hashCode => Object.hash(status, failure);

  @override
  String toString() =>
      'PageEdge(${status.name}${failure == null ? '' : ', $failure'})';
}

/// The loaded part of a list at one moment.
final class PagedSnapshot<T> {
  /// Creates a snapshot.
  const PagedSnapshot({
    required this.items,
    required this.next,
    required this.previous,
    this.hasValue = true,
    this.isFetching = false,
    this.isStale = false,
    this.hasPendingWrites = false,
    this.failure,
  });

  /// A list with nothing loaded.
  const PagedSnapshot.empty({this.isFetching = false, this.failure})
    : items = const [],
      next = const PageEdge(PageEdgeStatus.end),
      previous = const PageEdge(PageEdgeStatus.end),
      hasValue = false,
      isStale = false,
      hasPendingWrites = false;

  /// The items of the loaded pages. Each one is there once. The list cannot be
  /// changed.
  final List<T> items;

  /// The end of the loaded part.
  final PageEdge next;

  /// The start of the loaded part.
  final PageEdge previous;

  /// Whether a page was loaded. The list can still be empty.
  final bool hasValue;

  /// Whether a request for the loaded part is running.
  final bool isFetching;

  /// Whether some of the pages are due for a refresh.
  final bool isStale;

  /// Whether unanswered writes changed some of the items.
  final bool hasPendingWrites;

  /// Why the loaded part, or the first page, could not be loaded.
  final DataFailure? failure;

  /// Whether the first page is loading.
  bool get isLoading => !hasValue && isFetching;

  /// Whether the loaded part is being refreshed.
  bool get isRefreshing => hasValue && isFetching;

  @override
  bool operator ==(Object other) =>
      other is PagedSnapshot<T> &&
      identical(other.items, items) &&
      other.next == next &&
      other.previous == previous &&
      other.hasValue == hasValue &&
      other.isFetching == isFetching &&
      other.isStale == isStale &&
      other.hasPendingWrites == hasPendingWrites &&
      other.failure == failure;

  @override
  int get hashCode => Object.hash(
    identityHashCode(items),
    next,
    previous,
    hasValue,
    isFetching,
    isStale,
    hasPendingWrites,
    failure,
  );

  /// Leaves the items out, because they can be private.
  @override
  String toString() =>
      'PagedSnapshot(${items.length} items, next: ${next.status.name}, '
      'previous: ${previous.status.name})';
}

/// Where a page starts, and in which direction it was loaded.
final class _PageAt<C extends Object> {
  const _PageAt(this.cursor, {this.isBackward = false});

  final C? cursor;
  final bool isBackward;
}

/// One page in the window of a [Pager].
final class _Slot<T, C extends Object> {
  _Slot(this.at, this.query, this.page);

  final _PageAt<C> at;
  final DataQuery<DataPage<T, C>> query;
  // _drop or _end of the pager cancels it.
  // ignore: cancel_subscriptions
  late final StreamSubscription<DataSnapshot<DataPage<T, C>>> subscription;

  /// What is shown. Until the page is loaded this can be the page that it
  /// replaces.
  DataPage<T, C>? page;

  /// Whether [page] was loaded for this place.
  bool isLoaded = false;
  DataSnapshot<DataPage<T, C>> snapshot = const DataSnapshot.empty();

  bool get isFetching => snapshot.activity == FetchActivity.fetching;
}

/// Loads a list page by page and keeps a limited part of it.
///
/// Pages are linked: the end of one is the start of the next. If a page changes
/// where it ends, the following ones are loaded again from there, so no item is
/// missing in between. The old ones are shown meanwhile.
///
/// It ends with a [ScopeChangedFailure] when the client changes scope.
final class Pager<T, C extends Object> {
  Pager._(this._client, this.query, C? from) {
    if (query.maxPages < 1) {
      throw const ConfigurationFailure('maxPages must be at least 1.');
    }
    _slots.add(_open(_PageAt(from)));
    _update();
  }

  /// How many pages in a row may bring nothing new before the list ends.
  static const _maxPagesWithoutProgress = 3;

  final DataClient _client;

  /// What is loaded.
  final InfiniteDataQuery<T, C> query;

  final List<_Slot<T, C>> _slots = [];

  /// The pages that were removed at the start, so that they can be found again.
  final List<_PageAt<C>> _before = [];
  final Set<MultiStreamController<PagedSnapshot<T>>> _listeners = {};
  final Set<MultiStreamController<PagedSnapshot<T>>> _behind = {};
  PrefetchHandle? _prefetch;
  QueryKey? _prefetched;
  Future<void>? _refreshing;
  bool _isPaused = false;
  bool _isClosed = false;

  /// The current state.
  PagedSnapshot<T> get snapshot => _snapshot;
  PagedSnapshot<T> _snapshot = const PagedSnapshot.empty(isFetching: true);

  /// Whether it was closed, or ended with its scope or client.
  bool get isClosed => _isClosed;

  /// How many pages are loaded or loading.
  int get pageCount => _slots.length;

  /// The current state and every change. A paused listener gets only the newest
  /// one when it resumes.
  late final Stream<PagedSnapshot<T>> stream = Stream.multi((controller) {
    controller.add(_snapshot);
    if (_isClosed) {
      controller.close();
      return;
    }
    _listeners.add(controller);
    controller
      ..onResume = () {
        if (_behind.remove(controller)) controller.add(_snapshot);
      }
      ..onCancel = () {
        _listeners.remove(controller);
        _behind.remove(controller);
      };
  });

  /// Loads the page after the last one, or tries it again after a failure. Does
  /// nothing at the end or while it is loading.
  void loadNext() {
    if (_isClosed) return;
    final last = _slots.last;
    if (last.page == null) return _retry(last);
    if (!last.isLoaded || _snapshot.next.status != PageEdgeStatus.ready) return;
    final slot = _open(_PageAt(last.page!.next));
    _slots.add(slot);
    _onAdded(slot);
  }

  /// Loads the page before the first one, or tries it again after a failure.
  /// Does nothing at the start or while it is loading.
  void loadPrevious() {
    if (_isClosed) return;
    _prefetch?.cancel();
    _prefetch = null;
    final first = _slots.first;
    if (first.page == null) return _retry(first);
    if (!first.isLoaded || _snapshot.previous.status != PageEdgeStatus.ready) {
      return;
    }
    final at = _before.isNotEmpty
        ? _before.removeLast()
        : _PageAt(first.page!.previous, isBackward: true);
    final slot = _open(at);
    _slots.insert(0, slot);
    _onAdded(slot);
  }

  void _onAdded(_Slot<T, C> slot) {
    if (slot.isLoaded) {
      _link(slot);
      _trim(slot);
    }
    _update();
  }

  void _retry(_Slot<T, C> slot) {
    if (slot.isFetching || slot.snapshot.failure == null) return;
    _client.refresh(slot.query, priority: RequestPriority.visible).ignore();
  }

  /// Loads the pages in memory again, one after another, and keeps showing the
  /// old ones meanwhile. Stops at the first failure.
  ///
  /// The future completes when it is done and never fails. A failure is in
  /// [snapshot].
  Future<void> refresh() => _refreshing ??= _refresh().whenComplete(() {
    _refreshing = null;
  });

  Future<void> _refresh() async {
    // Later pages can be replaced meanwhile, so look again after each one.
    for (var i = 0; !_isClosed && i < _slots.length; i++) {
      final slot = _slots[i];
      var isDone = true;
      try {
        await _client.refresh(slot.query, priority: RequestPriority.visible);
      } on DataFailure {
        isDone = false;
      }
      if (_isClosed) return;
      // The stream reports it a moment later. The next step needs it now.
      if (_slots.contains(slot)) _onPage(slot, _client.peek(slot.query));
      if (!isDone) return;
    }
  }

  /// Goes back to the first page and removes the others.
  void restart() {
    if (_isClosed) return;
    final old = [..._slots];
    _slots.clear();
    _before.clear();
    _slots.add(_open(const _PageAt(null)));
    old.forEach(_drop);
    _update();
  }

  /// Stops updates and polling while the list is not visible.
  void pause() {
    if (_isPaused || _isClosed) return;
    _isPaused = true;
    for (final slot in _slots) {
      slot.subscription.pause();
    }
  }

  /// Continues after [pause].
  void resume() {
    if (!_isPaused || _isClosed) return;
    _isPaused = false;
    for (final slot in _slots.toList()) {
      slot.subscription.resume();
    }
  }

  /// Stops loading. The pages stay cached like any other value.
  void close() => _end(const PagedSnapshot.empty(failure: ClosedFailure()));

  void _end(PagedSnapshot<T> last) {
    if (_isClosed) return;
    _isClosed = true;
    _prefetch?.cancel();
    for (final slot in _slots) {
      unawaited(slot.subscription.cancel());
    }
    _slots.clear();
    _snapshot = last;
    for (final listener in _listeners.toList()) {
      if (last.failure is! ClosedFailure) listener.add(last);
      listener.close();
    }
    _listeners.clear();
    _behind.clear();
  }

  _Slot<T, C> _open(_PageAt<C> at, {DataPage<T, C>? placeholder}) {
    final page = query._page(at);
    final slot = _Slot<T, C>(at, page, placeholder);
    slot.subscription = _client
        .watch(page)
        .listen(
          (snapshot) => _onPage(slot, snapshot),
          onError: (Object error) => _onPage(
            slot,
            DataSnapshot.empty(failure: error is DataFailure ? error : null),
          ),
        );
    if (_isPaused) slot.subscription.pause();
    slot.snapshot = _client.peek(page);
    if (slot.snapshot.valueOrNull case final cached?) {
      slot
        ..page = cached
        ..isLoaded = true;
    }
    return slot;
  }

  void _drop(_Slot<T, C> slot) {
    unawaited(slot.subscription.cancel());
    // Another slot, or another pager, may use the same page.
    if (!_slots.any((other) => other.query.key == slot.query.key)) {
      _client._forget(slot.query.key);
    }
  }

  void _onPage(_Slot<T, C> slot, DataSnapshot<DataPage<T, C>> snapshot) {
    if (_isClosed || !_slots.contains(slot)) return;
    if (snapshot.failure case final failure?
        when failure is ScopeChangedFailure || failure is ClosedFailure) {
      return _end(PagedSnapshot.empty(failure: failure));
    }
    slot.snapshot = snapshot;
    final isFirst = !slot.isLoaded && snapshot.hasValue;
    if (snapshot.valueOrNull case final page?) {
      slot
        ..page = page
        ..isLoaded = true;
    } else if (slot.isLoaded || snapshot.failure is AccessFailure) {
      slot
        ..page = null
        ..isLoaded = false;
    }
    if (slot.isLoaded) {
      _link(slot);
      if (isFirst) _trim(slot);
    }
    _update();
  }

  /// Makes the pages around [slot] fit to where it starts and ends now.
  void _link(_Slot<T, C> slot) {
    final index = _slots.indexOf(slot);
    final page = slot.page!;
    if (index + 1 < _slots.length && !slot.at.isBackward) {
      _linkNeighbor(index, 1, page.next, isBackward: false);
    }
    if (index > 0 && _slots[index - 1].at.isBackward) {
      _linkNeighbor(index, -1, page.previous, isBackward: true);
    }
  }

  void _linkNeighbor(
    int index,
    int step,
    C? cursor, {
    required bool isBackward,
  }) {
    void removeNeighbor() {
      _drop(_slots.removeAt(step > 0 ? index + 1 : --index));
    }

    bool hasNeighbor() => step > 0 ? index + 1 < _slots.length : index > 0;

    final at = _PageAt<C>(cursor, isBackward: isBackward);
    final key = cursor == null ? null : query._page(at).key;
    final fits = _slots.indexWhere((other) => other.query.key == key);
    if (key == null || fits >= 0) {
      // The list ends here, continues at a later page, or goes in a circle.
      final isAhead = step > 0 ? fits > index : fits >= 0 && fits < index;
      while (hasNeighbor() &&
          !(isAhead && _slots[index + step].query.key == key)) {
        removeNeighbor();
      }
      return;
    }
    final old = _slots[index + step];
    _slots[index + step] = _open(at, placeholder: old.page);
    _drop(old);
    final next = _slots[index + step];
    if (next.isLoaded) _link(next);
  }

  /// Keeps the window small after [slot] was loaded.
  void _trim(_Slot<T, C> slot) {
    while (_slots.length > query.maxPages) {
      final isInSecondHalf = _slots.indexOf(slot) * 2 >= _slots.length;
      if (isInSecondHalf) {
        final removed = _slots.removeAt(0);
        // A page that was loaded backwards can be found the same way.
        if (!removed.at.isBackward) _before.add(removed.at);
        _drop(removed);
      } else {
        _drop(_slots.removeLast());
      }
    }
  }

  void _update() {
    if (_isClosed) return;
    final next = _build();
    _prefetchNext();
    if (next == _snapshot) return;
    _snapshot = next;
    for (final listener in _listeners.toList()) {
      listener.isPaused ? _behind.add(listener) : listener.add(next);
    }
  }

  PagedSnapshot<T> _build() {
    final places = <Object, int>{};
    final versions = <int>[];
    final items = <T>[];
    var withoutProgress = 0;
    var isFetching = false, isStale = false, hasPending = false;
    DataFailure? failure;
    if (_slots.every((slot) => slot.page == null)) {
      return PagedSnapshot.empty(
        isFetching: _slots.any((slot) => slot.isFetching),
        failure: _slots.first.snapshot.failure,
      );
    }
    for (final slot in _slots) {
      final snapshot = slot.snapshot;
      final page = slot.page;
      // The edges report pages that are missing.
      if (page == null) continue;
      isFetching |= slot.isFetching;
      isStale |= snapshot.isStale || !slot.isLoaded;
      hasPending |= snapshot.pendingWrites > 0;
      failure ??= snapshot.failure;
      final before = items.length;
      final version = slot.isLoaded ? snapshot.revision : -1;
      for (final item in page.items) {
        final id = query.idOf(item);
        final place = places[id];
        if (place == null) {
          places[id] = items.length;
          items.add(item);
          versions.add(version);
        } else if (version > versions[place]) {
          items[place] = item;
          versions[place] = version;
        }
      }
      withoutProgress = items.length == before ? withoutProgress + 1 : 0;
    }
    return PagedSnapshot(
      items: _same(items) ? _snapshot.items : List.unmodifiable(items),
      next: _nextEdge(withoutProgress),
      previous: _previousEdge(),
      isFetching: isFetching,
      isStale: isStale,
      hasPendingWrites: hasPending,
      failure: failure,
    );
  }

  bool _same(List<T> items) {
    final old = _snapshot.items;
    if (!_snapshot.hasValue || items.length != old.length) return false;
    for (var i = 0; i < items.length; i++) {
      if (!identical(items[i], old[i])) return false;
    }
    return true;
  }

  static PageEdge _missing(_Slot<Object?, Object> slot) => slot.isFetching
      ? const PageEdge(PageEdgeStatus.loading)
      : PageEdge(PageEdgeStatus.failed, slot.snapshot.failure);

  PageEdge _nextEdge(int withoutProgress) {
    final last = _slots.last;
    final page = last.page;
    if (page == null) return _missing(last);
    final cursor = page.next;
    if (cursor == null) return const PageEdge(PageEdgeStatus.end);
    final key = query._page(_PageAt(cursor)).key;
    if (withoutProgress >= _maxPagesWithoutProgress ||
        _slots.any((slot) => slot.query.key == key)) {
      return const PageEdge(
        PageEdgeStatus.end,
        DataFormatFailure(cause: 'The pages do not move forward'),
      );
    }
    return const PageEdge(PageEdgeStatus.ready);
  }

  PageEdge _previousEdge() {
    final first = _slots.first;
    final page = first.page;
    if (page == null) return _missing(first);
    if (_before.isNotEmpty) return const PageEdge(PageEdgeStatus.ready);
    final cursor = page.previous;
    if (cursor == null || query.fetchPrevious == null) {
      return const PageEdge(PageEdgeStatus.end);
    }
    final key = query._page(_PageAt(cursor, isBackward: true)).key;
    return PageEdge(
      _slots.any((slot) => slot.query.key == key)
          ? PageEdgeStatus.end
          : PageEdgeStatus.ready,
    );
  }

  void _prefetchNext() {
    final last = _slots.last;
    if (!query.prefetchNext || _isPaused || !last.isLoaded) return;
    final cursor = last.page!.next;
    if (cursor == null) return;
    final page = query._page(_PageAt(cursor));
    if (page.key == _prefetched) return;
    _prefetched = page.key;
    _prefetch?.cancel();
    _prefetch = _client.prefetch(page);
  }
}
