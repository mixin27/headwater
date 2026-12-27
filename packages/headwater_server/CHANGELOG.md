## 0.1.0-dev.1

- Answer devices that use `headwater_protocol` with `SyncServer`, as a handler or
  middleware for shelf.
- Apply each write once, also if it comes again after a crash or several times at
  the same time.
- Describe actions with `ServerOperation`, and edits of records with
  `recordEdits`.
- Limit what a user can read with `mayRead` and `view`.
- Save in PostgreSQL with `PostgresStore`, together with your own tables, and in
  the same tables as the server for Node.js.
- Tell devices about changes at once, also those made on another server.
