#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${INSTALL_DIR:-/Applications}"
BUILD="$ROOT/build/release"

generator=""
if command -v xcodegen >/dev/null 2>&1; then
  generator="xcodegen"
elif [ -x /tmp/xcg/xcodegen/bin/xcodegen ]; then
  generator="/tmp/xcg/xcodegen/bin/xcodegen"
fi

echo "== helper"
(cd "$ROOT/agent" && npm install --no-audit --no-fund && npm run build)

echo "== release build"
if [ -n "$generator" ]; then
  (cd "$ROOT" && "$generator" generate)
elif [ ! -d "$ROOT/Fourcus.xcodeproj" ]; then
  echo "xcodegen is required to create the project: brew install xcodegen"
  exit 1
fi
mkdir -p "$ROOT/build"
xcodebuild -project "$ROOT/Fourcus.xcodeproj" -scheme Fourcus -configuration Release \
  -destination 'platform=macOS' -derivedDataPath "$BUILD" build >"$ROOT/build/release.log" 2>&1 \
  || { tail -30 "$ROOT/build/release.log"; echo "build failed, see build/release.log"; exit 1; }

echo "== install to $DEST"
mkdir -p "$DEST"
pkill -x Fourcus 2>/dev/null || true
rm -rf "$DEST/Fourcus.app"
ditto "$BUILD/Build/Products/Release/Fourcus.app" "$DEST/Fourcus.app"

if [ "${NO_OPEN:-0}" != "1" ]; then
  open "$DEST/Fourcus.app"
fi
echo "installed $DEST/Fourcus.app"
