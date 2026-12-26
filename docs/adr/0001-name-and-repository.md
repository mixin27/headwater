# ADR 1: Name and repository

Status: accepted, 2026-12-26

- The family is called **headwater**. `dataflow` is taken on pub.dev. On
  2026-12-26 the pub.dev API returned 404 for `headwater` and its `_core`,
  `_flutter`, `_sync`, `_drift`, `_dio`, `_realtime`, `_entities`, `_testing`
  and `_devtools` names. `headwater_tracelens` was not checked. Names are not
  reserved until published, so check again first.
- MIT license, native pub workspace, no Melos, SDK `^3.10.0`, as in TraceLens.
- Workspace members are listed by path. Globs need Dart 3.11.
- Pure Dart packages are created with `dart create`. The Flutter package
  template adds a Flutter dependency, which would break command-line and server
  use.
