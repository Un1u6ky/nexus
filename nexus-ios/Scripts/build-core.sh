#!/bin/bash
set -euo pipefail

IOS="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$IOS/.." && pwd)"
export PATH="$HOME/.cargo/bin:$PATH"
export CARGO_TARGET_DIR="$REPO/target"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

case "${PLATFORM_NAME:-iphoneos}" in
iphonesimulator)
    TARGET="aarch64-apple-ios-sim"
    SDK="iphonesimulator"
    ;;
*)
    TARGET="aarch64-apple-ios"
    SDK="iphoneos"
    ;;
esac

rustup target add "$TARGET"
cargo build -p nexus-ffi --release --target "$TARGET" --manifest-path "$REPO/Cargo.toml"

DEST="$IOS/Rust/lib/$SDK"
mkdir -p "$DEST"
ARCHIVE_TMP="$(mktemp "$DEST/.libnexus_ffi.XXXXXX")"
trap 'rm -f "$ARCHIVE_TMP"' EXIT
cp "$REPO/target/$TARGET/release/libnexus_ffi.a" "$ARCHIVE_TMP"
mv -f "$ARCHIVE_TMP" "$DEST/libnexus_ffi.a"
echo "Built $DEST/libnexus_ffi.a"
