/// A data client that shares and retries requests, serves cached data while it
/// refreshes, and keeps late responses from overwriting newer data.
///
/// ```dart
/// final client = DataClient();
/// final products = DataQuery<List<Product>>(
///   key: QueryKey(['products']),
///   fetcher: (context) => api.products(),
/// );
///
/// final list = await client.fetch(products);
/// final subscription = client.watch(products).listen(render);
/// ```
library;

// Only a package that keeps local edits needs an `EditStack`.
export 'package:headwater_core/headwater_core.dart' hide EditStack;

export 'src/client.dart'
    show
        BatchItem,
        ClientConfig,
        ClientExtension,
        ClientLink,
        ClientStats,
        DataClient,
        DataMutation,
        DataPage,
        DataQuery,
        EvictionPolicy,
        InfiniteDataQuery,
        MutationCancelled,
        MutationConfirmed,
        MutationHandle,
        MutationOutcome,
        MutationRejected,
        MutationStatus,
        MutationUncertain,
        PageEdge,
        PageEdgeStatus,
        PagedSnapshot,
        Pager,
        PrefetchHandle,
        PrefetchOutcome,
        QueryBatch,
        QueryEdit,
        QueryPolicy,
        ReadHandle,
        ReadMode,
        RequestPriority,
        RetryPolicy;
