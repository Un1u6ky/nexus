#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(cd .. && pwd)"
ICONS="$ROOT/assets/macos"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="dist/Nexus.app"
rm -rf "$APP" dist/NearbyDrop.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Nexus" "$APP/Contents/MacOS/Nexus"
cp App/Info.plist "$APP/Contents/Info.plist"
cp "$ICONS/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ICONS/MenuBarIcon.png" "$APP/Contents/Resources/MenuBarIcon.png"
chmod +x "$APP/Contents/MacOS/Nexus"
codesign --force --sign - --entitlements App/NearbyDrop.entitlements "$APP"
echo "Built $APP"
