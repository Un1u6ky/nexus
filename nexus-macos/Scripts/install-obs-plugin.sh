#!/bin/bash
# Builds the Nexus Camera source for OBS.
#   ./Scripts/install-obs-plugin.sh                 builds it and installs it into this user's OBS
#   ./Scripts/install-obs-plugin.sh --bundle DIR    builds it into DIR/nexus-camera.plugin only (the app bundle);
#                                                   Settings › OBS plug-in copies it into OBS on any Mac
# The OBS headers come from the installed OBS version, or OBS_VERSION, or the version below.
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_DIR=""
if [ "${1:-}" = "--bundle" ]; then
    BUNDLE_DIR="${2:?--bundle needs a folder}"
fi

OBS_APP="/Applications/OBS.app"
if [ -z "$BUNDLE_DIR" ] && [ ! -d "$OBS_APP" ]; then
    echo "OBS is not in /Applications. Install OBS, then run ./Scripts/install-obs-plugin.sh"
    exit 0
fi

if [ -d "$OBS_APP" ]; then
    VER="$(defaults read "$OBS_APP/Contents/Info" CFBundleShortVersionString)"
else
    VER="${OBS_VERSION:-33.0.0}"
fi
CACHE="${HOME}/Library/Caches/nexus-obs-plugin/${VER}"
SRC="$CACHE/obs-studio-${VER}"
SIMDE="$CACHE/simde-0.8.2"
mkdir -p "$CACHE"

if [ ! -f "$SRC/libobs/obs-module.h" ]; then
    archive="$CACHE/obs-studio.tar.gz"
    curl -fsSL "https://github.com/obsproject/obs-studio/archive/refs/tags/${VER}.tar.gz" -o "$archive"
    tar -xzf "$archive" -C "$CACHE"
fi

if [ ! -f "$SIMDE/simde/x86/sse2.h" ]; then
    archive="$CACHE/simde.tar.gz"
    curl -fsSL "https://github.com/simd-everywhere/simde/archive/refs/tags/v0.8.2.tar.gz" -o "$archive"
    tar -xzf "$archive" -C "$CACHE"
fi

cat > "$SRC/libobs/obsconfig.h" <<EOF
#pragma once
#define OBS_INSTALL_PREFIX ""
#define OBS_DATA_PATH "data"
#define OBS_VERSION "${VER}"
#define OBS_PLUGIN_DESTINATION "obs-plugins"
EOF

if [ -n "$BUNDLE_DIR" ]; then
    DEST="$BUNDLE_DIR/nexus-camera.plugin"
else
    DEST="${HOME}/Library/Application Support/obs-studio/plugins/nexus-camera.plugin"
fi

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/nexus-obs-plugin.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
PLUGIN="$STAGE/nexus-camera.plugin"
mkdir -p "$PLUGIN/Contents/MacOS"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
clang -bundle -undefined dynamic_lookup -O2 -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 \
    -isysroot "$SDK" \
    -I"$SRC/libobs" \
    -I"$SIMDE" \
    -o "$PLUGIN/Contents/MacOS/nexus-camera" \
    features/remote-camera/obs-plugin/NexusCameraSource.c
cp features/remote-camera/obs-plugin/Info.plist "$PLUGIN/Contents/Info.plist"

SIGN="${NEXUS_SIGN:-}"
if [ -z "$SIGN" ]; then
    SIGN="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)"
fi
if [ -z "$SIGN" ]; then
    SIGN="-"
fi
# The linked binary gets a new Mach-O UUID/signature on every build, so
# compare the inputs that define the plug-in instead of the binary bytes.
PLUGIN_HASH="$(
    {
        cat features/remote-camera/obs-plugin/NexusCameraSource.c
        cat features/remote-camera/obs-plugin/Info.plist
        printf '%s\n%s\n%s\n' "$VER" "$SIGN" \
            'clang -bundle -undefined dynamic_lookup -O2 -arch arm64 -arch x86_64 -mmacosx-version-min=14.0'
    } | shasum -a 256 | cut -d' ' -f1
)"
mkdir -p "$PLUGIN/Contents/Resources"
printf '%s\n' "$PLUGIN_HASH" > "$PLUGIN/Contents/Resources/source-hash"
codesign --force --sign "$SIGN" "$PLUGIN"

same_plugin() {
    [ -x "$DEST/Contents/MacOS/nexus-camera" ] &&
        [ "$(cat "$DEST/Contents/Resources/source-hash" 2>/dev/null || true)" = "$PLUGIN_HASH" ]
}

if same_plugin; then
    if [ -n "$BUNDLE_DIR" ]; then
        echo "Nexus Camera for OBS ${VER} is up to date at ${DEST}"
    else
        echo "Nexus Camera for OBS ${VER} is up to date at ${DEST}. Left it in place."
    fi
    exit 0
fi

mkdir -p "$(dirname "$DEST")"
rm -rf "$DEST"
cp -R "$PLUGIN" "$DEST"
if [ -n "$BUNDLE_DIR" ]; then
    echo "Built Nexus Camera for OBS ${VER} at ${DEST}"
else
    echo "Installed Nexus Camera for OBS ${VER} at ${DEST}"
    echo "Quit OBS and open it again. The source is named Nexus Camera."
fi
