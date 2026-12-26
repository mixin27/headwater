# Instructions for coding agents

These apply to every coding agent in this repository. People should read
CONTRIBUTING.md.

## Read first

- `docs/roadmap.md`: current status and evidence. Work on one approved
  milestone at a time, and stop for review when it is done.
- `docs/architecture.md` and `docs/adr/`: decisions that override the spec.
- `docs/archive/original-spec.md`: the original spec. Do not edit it.

## Hard rules

1. **Public text stays free of planning content.** READMEs, CHANGELOGs, pubspec
   descriptions, code comments in `lib/`, examples and release notes describe
   only what exists today. No milestone or test IDs, plan or roadmap text, spec
   references or promises. Do not link to `docs/roadmap.md`, `docs/adr/` or
   `docs/archive/` from them. `tool/check.dart --suite public-text` enforces it.
2. **Scaffold with official CLIs only.** `dart create` for pure Dart,
   `flutter create` for Flutter. Then add `resolution: workspace`, align the SDK
   constraint, register the package in the root `pubspec.yaml` and in
   `tool/src/boundaries.dart`, and delete sample code.
3. **Create a package only when its milestone starts.**
4. **Test races first.** Use `FakeClock` and controlled futures, never sleeps.
5. **Verify APIs** of other packages against their source or docs before use.
6. **Synthetic data only.** No real credentials, databases or services.
7. **No publishing, pushing or deploying.** Those are maintainer actions.
   `dart pub publish --dry-run` is allowed.
8. Preserve unrelated changes.

## Before finishing

Run `dart run tool/check.dart`. Record commands, results, SDK versions and
untested targets in `docs/roadmap.md`.
