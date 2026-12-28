#!/usr/bin/env bash
# Vercel skips a deployment if this ends with 0. That is only safe if nothing that
# the site shows has changed since the last one, so in doubt it ends with 1.
cd "$(dirname "$0")/../.." || exit 1
[ -n "${VERCEL_GIT_PREVIOUS_SHA:-}" ] || exit 1
# Someone deploys the same commit again, for example after adding a domain.
[ "$VERCEL_GIT_PREVIOUS_SHA" != "$(git rev-parse HEAD)" ] || exit 1
git diff --quiet "$VERCEL_GIT_PREVIOUS_SHA" HEAD -- \
  site packages examples/market server/node/README.md server/node/package.json \
  server/node/example protocol/v1 COMPATIBILITY.md || exit 1
