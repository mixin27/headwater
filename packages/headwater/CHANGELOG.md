## 0.1.0-dev.1

- Load data with `fetch`, `fetchOnce`, `start` and `refresh`. Reads of the same
  key share one request.
- Follow data with `watch` and `watchDependent`, and read memory with `peek`.
- Choose how each read uses the cache with seven read modes.
- Control how long data is fresh, kept and usable with `QueryPolicy`.
- Retry temporary failures, with a time limit for each request.
- Limit how many requests run at once, with the most important ones first.
- Load data early with `prefetch`, and many items at once with `QueryBatch`.
- Keep data current with `invalidate`, `invalidateTags`, `evict`, `revalidate`
  and polling.
- Save values on disk with a `codec` and `ClientConfig.store`, so they are there
  after a restart.
- Keep loaded values in your app's own tables with an `owner`.
- Send writes with `mutate`. Each one ends as confirmed, rejected, uncertain or
  cancelled.
- Show changes before the server answers with `DataMutation.edits` and
  `QueryEdit`, and take them back if it refuses them.
- Load long lists page by page with `InfiniteDataQuery` and `openPages`, with a
  limited number of pages in memory.
- Share records between queries with `DataQuery.entities`.
- Connect other packages to the life of a client with `attach`.
- See why data was loaded with `addObserver`, and what is in memory with
  `inspect`.
- Free memory with `releaseMemory`, and keep popular values longer with
  `EvictionPolicy.leastUsed`.
- Send less while a server is busy with `ClientConfig.adaptsToServer`.
- Switch users safely with `changeScope`, and sign in again when a session ends.
