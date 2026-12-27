## 0.1.0-dev.1

- Share records between queries with `EntityStore` and `EntityType`, including
  records inside other records.
- Decide which version is newer, by revision or by request order.
- Change records at once with `put`, `patch` and `remove` in a write, and take
  the change back if the server refuses it.
- Follow single records with `watch`, and groups of them with `EntityIndex`.
