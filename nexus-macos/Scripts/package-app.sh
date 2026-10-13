#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(cd .. && pwd)"
ICONS="$ROOT/assets/macos"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="App/Nexus.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Nexus" "$APP/Contents/MacOS/Nexus"
cp App/Info.plist "$APP/Contents/Info.plist"
cp "$ICONS/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ICONS/MenuBarIcon.png" "$APP/Contents/Resources/MenuBarIcon.png"
chmod +x "$APP/Contents/MacOS/Nexus"

SYNC="$APP/Contents/PlugIns/NexusFinderSync.appex/Contents"
mkdir -p "$SYNC/MacOS"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
swiftc -parse-as-library -module-name NexusFinderSync -O -swift-version 5 \
    -sdk "$SDK" -target arm64-apple-macosx14.0 \
    -framework AppKit -framework FinderSync \
    -Xlinker -bundle \
    -o "$SYNC/MacOS/NexusFinderSync" \
    nexus-app/Sources/finder-sync/FinderSync.swift
cp nexus-app/Sources/finder-sync/Info.plist "$SYNC/Info.plist"
codesign --force --sign - --entitlements App/FinderSync.entitlements "$APP/Contents/PlugIns/NexusFinderSync.appex"
codesign --force --sign - --entitlements App/Nexus.entitlements "$APP"
echo "Built $APP"
