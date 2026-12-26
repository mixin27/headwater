## 0.1.0-dev.1

- Load data with `fetch`, `fetchOnce`, `start` and `refresh`. Reads of the same
  key share one request.
- Follow data with `watch`, and read memory with `peek`.
- Control how long data is fresh, kept and usable with `QueryPolicy`.
- Update cached data with `invalidate` and `evict`, by key or key prefix.
- Switch users safely with `changeScope`.
