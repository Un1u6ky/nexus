#!/bin/sh
set -eu
if [ "$#" -ne 3 ]; then
    echo "usage: build-core.sh <ndk> <repo> <dest>" >&2
    exit 2
fi
NDK=$1
REPO=$2
DEST=$3
export PATH="$HOME/.cargo/bin:$PATH"
if ! command -v cargo >/dev/null 2>&1; then
    echo "Rust is not installed. Install rustup, then run: rustup target add aarch64-linux-android x86_64-linux-android" >&2
    exit 1
fi
if [ ! -d "$NDK" ]; then
    echo "Android NDK not found at $NDK. Install NDK (Side by side) from the Android SDK Manager." >&2
    exit 1
fi
HOST=$(find "$NDK/toolchains/llvm/prebuilt" -mindepth 1 -maxdepth 1 -type d | head -n 1)
BIN="$HOST/bin"
tool() {
    if [ -x "$BIN/$1" ]; then
        printf '%s\n' "$BIN/$1"
    else
        echo "NDK tool not found: $1 in $BIN" >&2
        exit 1
    fi
}
ARM_CC=$(tool aarch64-linux-android26-clang)
X64_CC=$(tool x86_64-linux-android26-clang)
AR=$(tool llvm-ar)
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$ARM_CC"
export CC_aarch64_linux_android="$ARM_CC"
export AR_aarch64_linux_android="$AR"
export CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="$X64_CC"
export CC_x86_64_linux_android="$X64_CC"
export AR_x86_64_linux_android="$AR"
export CARGO_TARGET_DIR="$REPO/target"
PAGE="-C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-Wl,-soname,libnexus_ffi.so"
if [ -n "${RUSTFLAGS:-}" ]; then
    export RUSTFLAGS="$RUSTFLAGS $PAGE"
else
    export RUSTFLAGS="$PAGE"
fi
if command -v rustup >/dev/null 2>&1; then
    rustup target add aarch64-linux-android x86_64-linux-android
fi
cargo build -p nexus-ffi --release --target aarch64-linux-android --manifest-path "$REPO/Cargo.toml"
cargo build -p nexus-ffi --release --target x86_64-linux-android --manifest-path "$REPO/Cargo.toml"
mkdir -p "$DEST/arm64-v8a" "$DEST/x86_64"
cp "$REPO/target/aarch64-linux-android/release/libnexus_ffi.so" "$DEST/arm64-v8a/libnexus_ffi.so"
cp "$REPO/target/x86_64-linux-android/release/libnexus_ffi.so" "$DEST/x86_64/libnexus_ffi.so"
