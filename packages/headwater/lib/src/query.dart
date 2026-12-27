part of 'client.dart';

/// How a read uses the cache and the network.
///
/// A cached value at or past its maximum age is never used. When watching, a
/// usable value is shown, marked stale if it is, while a request runs. The
/// exceptions are [networkFirst] and [networkOnly], which hide it at first.
enum ReadMode {
  /// Only the cache. A read without a usable value fails with a
  /// [CacheMissFailure].
  cacheOnly,

  /// A fresh value from the cache, else the network.
  cacheFirst,

  /// The network, or a usable cached value if the server cannot be reached.
  networkFirst,

  /// The network. The result is still cached for other reads.
  networkOnly,

  /// A usable cached value at once. If it is stale, it is refreshed in the
  /// background. This is the default.
  staleWhileRevalidate,

  /// A usable cached value at once, and always a refresh in the background.
  cacheAndNetwork,

  /// The network, without sharing or keeping the result. For one-shot reads of
  /// sensitive data. It cannot be watched, prefetched or refreshed.
  noStore,
}

/// How important a request is while others are waiting.
///
/// Waiting raises a request's importance over time, so none waits forever.
enum RequestPriority {
  /// The user is waiting for this very result.
  critical,

  /// Data on screen. Watched queries use this.
  visible,

  /// Other reads. This is the default for one-shot reads.
  normal,

  /// Data that may be needed soon.
  prefetch,

  /// Refreshing data that is already usable.
  background;

  bool get _isBackground => index >= RequestPriority.prefetch.index;
}

/// When and how often a failed request is tried again.
///
/// Only failures that can go away are retried, see [SourceFailure.canRetry].
/// Waits are random and grow with each try, and a server's requested wait is
/// respected.
final class RetryPolicy {
  /// Creates a policy.
  const RetryPolicy({
    this.maxAttempts = 3,
    this.baseDelay = const Duration(milliseconds: 250),
    this.maxDelay = const Duration(seconds: 5),
  });

  /// Tries once.
  const RetryPolicy.none() : this(maxAttempts: 1);

  /// How many tries there are in total.
  final int maxAttempts;

  /// The longest wait before the second try. It doubles for each later try.
  final Duration baseDelay;

  /// The longest wait between tries.
  final Duration maxDelay;

  void _validate() {
    if (maxAttempts < 1) {
      throw const ConfigurationFailure('maxAttempts must be at least 1.');
    }
    if (baseDelay.isNegative || maxDelay.isNegative) {
      throw const ConfigurationFailure('Retry delays must not be negative.');
    }
  }

  Duration _delay(int attempt, Random random, Duration? retryAfter) {
    var ceiling = baseDelay;
    for (var i = 1; i < attempt && ceiling < maxDelay; i++) {
      ceiling *= 2;
    }
    if (ceiling > maxDelay) ceiling = maxDelay;
    final wait = ceiling * random.nextDouble();
    return retryAfter != null && retryAfter > wait ? retryAfter : wait;
  }
}

/// How a query is read, retried and kept.
final class QueryPolicy {
  /// Creates a policy.
  const QueryPolicy({
    this.mode = ReadMode.staleWhileRevalidate,
    this.staleTime = const Duration(seconds: 30),
    this.retentionTime = const Duration(minutes: 5),
    this.maxAge = const Duration(hours: 24),
    this.staleIfError = false,
    this.timeout = const Duration(seconds: 30),
    this.retry = const RetryPolicy(),
  });

  /// How reads use the cache and the network.
  final ReadMode mode;

  /// How long a value is served without a refresh.
  final Duration staleTime;

  /// How long an unused value stays in memory.
  final Duration retentionTime;

  /// The age at which a value is no longer served, even if refreshing fails.
  final Duration maxAge;

  /// Whether a [ReadMode.cacheFirst] read may return a stale value when the
  /// server cannot be reached.
  final bool staleIfError;

  /// The most time a request can take, including waiting and retries.
  final Duration timeout;

  /// When a failed request is tried again.
  final RetryPolicy retry;

  /// Throws a [ConfigurationFailure] if the settings contradict each other.
  void validate() {
    if (staleTime.isNegative || retentionTime.isNegative) {
      throw const ConfigurationFailure(
        'staleTime and retentionTime must not be negative.',
      );
    }
    if (maxAge <= Duration.zero) {
      throw const ConfigurationFailure('maxAge must be longer than zero.');
    }
    if (staleTime > maxAge) {
      throw const ConfigurationFailure(
        'staleTime must not be longer than maxAge.',
      );
    }
    if (timeout <= Duration.zero) {
      throw const ConfigurationFailure('timeout must be longer than zero.');
    }
    retry._validate();
  }
}

/// Describes a value and how to load it.
///
/// Queries are cheap to create. Two queries with equal keys share one cached
/// value and one request, so they must have the same type `T`. When they
/// differ in how they load, or in [policy], [tags] or [codec], the one used
/// last applies. They must all have an [owner] or [entities], or none of them.
final class DataQuery<T> {
  /// Creates a query from a function that returns the value.
  const DataQuery({
    required this.key,
    required Fetcher<T> fetcher,
    this.policy,
    this.tags,
    this.codec,
    this.owner,
    this.entities,
    this.group,
    this.label,
  }) : _fetcher = fetcher,
       _resultFetcher = null,
       _batch = null,
       _item = null;

  /// Creates a query from a function that also returns caching information, so
  /// that a server can confirm a cached value instead of sending it again.
  const DataQuery.withInfo({
    required this.key,
    required ResultFetcher<T> fetcher,
    this.policy,
    this.tags,
    this.codec,
    this.owner,
    this.entities,
    this.group,
    this.label,
  }) : _fetcher = null,
       _resultFetcher = fetcher,
       _batch = null,
       _item = null;

  const DataQuery._batched({
    required this.key,
    required QueryBatch<Object?, T> batch,
    required Object? item,
    this.policy,
    this.tags,
    this.codec,
    this.entities,
    this.label,
  }) : _fetcher = null,
       _resultFetcher = null,
       owner = null,
       _batch = batch,
       _item = item,
       group = null;

  /// Identifies the value.
  final QueryKey key;

  /// How the value is read and kept. `null` keeps the policy already in use for
  /// this key, or else the client's default.
  final QueryPolicy? policy;

  /// Names for groups of queries, for [DataClient.invalidateTags]. `null` keeps
  /// the tags already in use for this key.
  final Set<String>? tags;

  /// Saves the value in [ClientConfig.store], so it is there after a restart.
  /// `null` keeps the codec already in use for this key, and otherwise keeps the
  /// value in memory only.
  final ValueCodec<T>? codec;

  /// Keeps the value in your app's own tables instead of a separate copy.
  ///
  /// A loaded value is saved there first and then read back, and changes that
  /// your app makes to the tables are shown too. [QueryPolicy.maxAge] does not
  /// apply, because the records are your app's data. Until a load succeeds they
  /// count as stale.
  final RecordOwner<T>? owner;

  /// Shares the records in the value with other queries, so that all of them
  /// show the same version. Needs [ClientConfig.entities].
  final EntityShape<T>? entities;

  /// Queries in the same group share a request limit. Use the host name if your
  /// app talks to several servers. `null` applies only the overall limit.
  final String? group;

  /// A name for diagnostic events. Use a constant without private data.
  final String? label;

  final Fetcher<T>? _fetcher;
  final ResultFetcher<T>? _resultFetcher;
  final QueryBatch<Object?, T>? _batch;
  final Object? _item;

  /// Calls [action] with the type this query was created with.
  ///
  /// Dart infers a wider one in places like `print(await client.fetch(query))`.
  R _withType<R>(R Function<X>(DataQuery<X> query) action) => action<T>(this);

  FutureOr<FetchResult<T>> _load(QueryContext context) {
    final withInfo = _resultFetcher;
    if (withInfo != null) return withInfo(context);
    final result = _fetcher!(context);
    return result is Future<T> ? result.then(Fetched.new) : Fetched(result);
  }

  /// Loads the value, and handles a confirmation of a value we do not have.
  Future<FetchResult<T>> _loadChecked(
    QueryContext context,
    bool Function() hasValue,
  ) async {
    final first = await _load(context);
    if (first is Fetched<T> || hasValue()) return first;
    final second = await _load(
      QueryContext(
        scope: context.scope,
        cancelSignal: context.cancelSignal,
        operationId: context.operationId,
        attempt: context.attempt,
        timeLeft: context.timeLeft,
      ),
    );
    if (second is Fetched<T>) return second;
    throw const DataFormatFailure(cause: 'Not modified, but nothing is cached');
  }
}
