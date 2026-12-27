## 0.1.0-dev.1

- Provide a client with `DataClientScope`, which also follows the app's
  lifecycle and frees memory when the system asks for it.
- Build from a query with `QueryBuilder`, or from part of one with
  `QuerySelector`.
- Build from live topics with `LiveBuilder` and `LiveSelector`.
- Show long lists with `PagedBuilder` and `PagedListView`, which loads more in
  both directions and keeps its place.
