#!/usr/bin/env bash
# Builds examples/market into public/demo/market. Uses your Flutter, or gets this
# version if there is none, as on Vercel.
set -euo pipefail

flutter_version=3.50.4

cd "$(dirname "$0")/.."
site=$PWD
target=$site/public/demo/market

if ! command -v flutter >/dev/null; then
  if [ ! -x .flutter/bin/flutter ]; then
    rm -rf .flutter
    git clone --quiet --depth 1 --branch "$flutter_version" \
      https://github.com/flutter/flutter.git .flutter
  fi
  export PATH=$site/.flutter/bin:$PATH
fi

cd ../examples/market
flutter build web --release --base-href /demo/market/ --no-web-resources-cdn --no-wasm-dry-run

rm -rf "$target"
mkdir -p "$target"
cp -R build/web/. "$target"
# The app draws with CanvasKit. These belong to other ways to draw, or to
# debugging, and are most of the size.
rm -rf "$target"/canvaskit/{skwasm,wimp}* "$target"/canvaskit/*webparagraph*
find "$target" \( -name '*.symbols' -o -name .last_build_id \) -delete
