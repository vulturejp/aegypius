#!/bin/sh
# Creates build/yaegi-v2: yaegi v2.0.1 from the Go module cache with
# patches/yaegi-v2.0.1-ios.patch applied (iOS build fix, stdin/args/CallMain
# for the app). core/go.mod points there with a replace directive.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=v2.0.1
SRC="$(cd "$ROOT/core" && go mod download -json github.com/traefik/yaegi/v2@$VERSION | sed -n 's/.*"Dir": "\(.*\)".*/\1/p')"
DEST="$ROOT/build/yaegi-v2"
rm -rf "$DEST"
mkdir -p "$ROOT/build"
cp -R "$SRC" "$DEST"
chmod -R u+w "$DEST"
cd "$DEST"
git init -q
git add -A
git -c user.name=prepare -c user.email=prepare@localhost commit -qm "yaegi $VERSION"
git apply --index "$ROOT/patches/yaegi-v2.0.1-ios.patch"
echo "prepared $DEST"
