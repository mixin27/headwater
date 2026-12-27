# Releasing

For maintainers. Only a maintainer publishes, pushes and tags.

## Before the first release

- The repository is on GitHub, and CI passed there on Linux, Windows and with the
  lowest SDK. The links in the READMEs need it too.
- Private vulnerability reporting is on (Settings, Code security).
- The names are still free on pub.dev and npm. Publishing reserves them.
- Decide on a verified publisher for pub.dev.

## Which version

Until then the packages have `0.1.0-dev.1` and `publish_to: none`.

- Publish `0.1.0-dev.1` first, and use it in a real app. pub.dev offers a
  pre-release only to people who ask for one.
- Then `0.1.0` for the packages that `COMPATIBILITY.md` calls a preview, once CI is
  green and they ran in an app on devices.
- The experimental ones stay at `-dev` until they ran against a real backend for some
  weeks. A stable version cannot depend on a pre-release without a warning. This
  matters for `headwater_flutter`, which needs `headwater_realtime`.
- `1.0.0` only when a package has had no breaking change for a while.

## Steps

1. Set the version and changelog of what changed, and the version of each headwater
   dependency that needs the change. Change `COMPATIBILITY.md` if needed.
2. `dart run tool/api.dart`, and read the difference in `docs/api`. A line that went
   away or changed is a breaking change.
3. Remove `publish_to: none` from the packages to publish.
4. Build the DevTools extension:

   ```bash
   cd devtools_extension
   dart run devtools_extensions build_and_copy --source=. --dest=../packages/headwater_devtools/extension/devtools
   dart run devtools_extensions validate --package=../packages/headwater_devtools
   ```

5. Start PostgreSQL as in `CONTRIBUTING.md`, and run `dart run tool/check.dart` and
   `dart run tool/check.dart --suite browser`.
6. Run the integration tests of the examples on a phone.
7. Commit. `dart run tool/release.dart` tries to publish a copy of that commit and
   prints the order.
8. `dart pub publish` in each package, in that order. Wait until pub.dev shows one
   before the next.
9. In `server/node`: remove `private` from `package.json`, then `npm publish --dry-run`,
   read the list of files, and `npm publish`. Add `--tag next` for a pre-release.
10. Tag each as `<package>-v<version>`, and push the tags.

A published version cannot be removed. If one is bad, retract it on pub.dev within
seven days, or `npm deprecate` it, and publish a fixed one.
