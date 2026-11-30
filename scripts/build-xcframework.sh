#!/bin/sh
# Builds build/Playground.xcframework from core/playground with gomobile.
# Requires: go, gomobile and gobind (go install golang.org/x/mobile/cmd/{gomobile,gobind}@latest; gomobile init)
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$(go env GOPATH)/bin:$PATH"
mkdir -p "$ROOT/build"
# The patched yaegi v2 (see scripts/prepare-yaegi-v2.sh).
[ -d "$ROOT/build/yaegi-v2" ] || "$ROOT/scripts/prepare-yaegi-v2.sh"
cd "$ROOT/core"
gomobile bind \
  -target ios,iossimulator \
  -iosversion 17.0 \
  -trimpath \
  -ldflags "-s -w" \
  -o "$ROOT/build/Playground.xcframework" \
  ./playground
echo "built $ROOT/build/Playground.xcframework"
