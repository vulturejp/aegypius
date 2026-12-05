#!/bin/sh
# Builds app/Packages/GitKit/libgit2.xcframework (static libgit2 for iOS,
# the iOS simulator, and macOS for `swift test`) from the official libgit2
# sources, pinned to LIBGIT2_TAG.
#
# Git is an app feature, so it lives on the Swift side (the GitKit package);
# the Go core knows nothing about it. HTTPS uses the system TLS (SecureTransport);
# there is no SSH. Regex, zlib and the HTTP parser are libgit2's bundled
# copies, so nothing outside the iOS SDK is needed (the SDK has no libpcre).
#
# Requires: cmake (brew install cmake), Xcode.
set -eu
LIBGIT2_TAG=v1.9.7
LIBGIT2_COMMIT=49e408b3208bc3093757a1c2db938d3590f3f412
IOS_VERSION=17.0
MACOS_VERSION=14.0

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/build/libgit2-work"
SRC="$WORK/src"
OUT="$ROOT/app/Packages/GitKit/libgit2.xcframework"

mkdir -p "$WORK"
if [ ! -d "$SRC/.git" ]; then
  git clone --quiet --depth 1 --branch "$LIBGIT2_TAG" https://github.com/libgit2/libgit2 "$SRC"
fi
actual="$(git -C "$SRC" rev-parse HEAD)"
if [ "$actual" != "$LIBGIT2_COMMIT" ]; then
  echo "libgit2 $LIBGIT2_TAG is $actual, expected $LIBGIT2_COMMIT" >&2
  exit 1
fi

# build <name> <system> <sdk> <deployment target>
build() {
  dir="$WORK/$1"
  cmake -S "$SRC" -B "$dir" \
    -DCMAKE_SYSTEM_NAME="$2" \
    -DCMAKE_OSX_SYSROOT="$3" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$4" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_TESTS=OFF \
    -DBUILD_CLI=OFF \
    -DBUILD_EXAMPLES=OFF \
    -DBUILD_FUZZERS=OFF \
    -DUSE_SSH=OFF \
    -DUSE_HTTPS=SecureTransport \
    -DUSE_SHA1=CollisionDetection \
    -DUSE_SHA256=CommonCrypto \
    -DREGEX_BACKEND=builtin \
    -DUSE_BUNDLED_ZLIB=ON \
    -DUSE_HTTP_PARSER=builtin \
    -DUSE_NTLMCLIENT=OFF \
    -DUSE_GSSAPI=OFF \
    -DUSE_ICONV=ON \
    > "$dir.log" 2>&1 || { tail -30 "$dir.log" >&2; exit 1; }
  cmake --build "$dir" --config Release --target libgit2package -j "$(sysctl -n hw.ncpu)" \
    >> "$dir.log" 2>&1 || { tail -30 "$dir.log" >&2; exit 1; }
}

build iphoneos iOS iphoneos "$IOS_VERSION"
build iphonesimulator iOS iphonesimulator "$IOS_VERSION"
build macosx Darwin macosx "$MACOS_VERSION"

# Headers with a module map, so Swift can `import Clibgit2`.
HEADERS="$WORK/headers"
rm -rf "$HEADERS"
mkdir -p "$HEADERS"
cp -R "$SRC/include/" "$HEADERS/"
cat > "$HEADERS/module.modulemap" <<'EOF'
module Clibgit2 {
    header "git2.h"
    link "iconv"
    link framework "Security"
    link framework "CoreFoundation"
    export *
}
EOF

rm -rf "$OUT"
xcodebuild -create-xcframework \
  -library "$WORK/iphoneos/libgit2.a" -headers "$HEADERS" \
  -library "$WORK/iphonesimulator/libgit2.a" -headers "$HEADERS" \
  -library "$WORK/macosx/libgit2.a" -headers "$HEADERS" \
  -output "$OUT" > /dev/null
echo "built $OUT (libgit2 $LIBGIT2_TAG)"
