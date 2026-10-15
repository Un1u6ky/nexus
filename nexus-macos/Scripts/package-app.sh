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
SIGN="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)"
if [ -z "$SIGN" ]; then
    SIGN="-"
fi
swiftc -parse-as-library -module-name NexusFinderSync -O -swift-version 5 \
    -sdk "$SDK" -target arm64-apple-macosx14.0 \
    -framework AppKit -framework FinderSync \
    -Xlinker -bundle \
    -o "$SYNC/MacOS/NexusFinderSync" \
    nexus-app/Sources/finder-sync/FinderSync.swift
cp nexus-app/Sources/finder-sync/Info.plist "$SYNC/Info.plist"
codesign --force --sign "$SIGN" --entitlements App/FinderSync.entitlements "$APP/Contents/PlugIns/NexusFinderSync.appex"

CAM="$APP/Contents/PlugIns/NexusCamera.appex/Contents"
mkdir -p "$CAM/MacOS"
swiftc -parse-as-library -module-name NexusCamera -O -swift-version 5 \
    -sdk "$SDK" -target arm64-apple-macosx14.0 \
    -framework Foundation -framework CoreMedia -framework CoreMediaIO -framework CoreVideo \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o "$CAM/MacOS/NexusCamera" \
    nexus-app/Sources/camera-extension/CameraExtension.swift
cp nexus-app/Sources/camera-extension/Info.plist "$CAM/Info.plist"
codesign --force --sign "$SIGN" --entitlements App/CameraExtension.entitlements "$APP/Contents/PlugIns/NexusCamera.appex"

MIC="$HOME/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver/Contents"
mkdir -p "$MIC/MacOS"
clang -bundle -O2 -framework CoreAudio -framework CoreFoundation \
    -o "$MIC/MacOS/NexusMicrophone" \
    nexus-app/Sources/microphone-driver/NexusMicrophone.c
cp nexus-app/Sources/microphone-driver/Info.plist "$MIC/Info.plist"
codesign --force --sign "$SIGN" "$HOME/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver"

DAL="App/NexusCamera.plugin/Contents"
mkdir -p "$DAL/MacOS"
clang -bundle -O2 -Wno-deprecated-declarations -framework CoreMedia -framework CoreMediaIO -framework CoreVideo -framework CoreFoundation \
    -o "$DAL/MacOS/NexusCamera" \
    nexus-app/Sources/camera-plugin/NexusCameraPlugin.c
cp nexus-app/Sources/camera-plugin/Info.plist "$DAL/Info.plist"
codesign --force --sign "$SIGN" "App/NexusCamera.plugin"

codesign --force --sign "$SIGN" --entitlements App/Nexus.entitlements "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f -R "$APP" || true
echo "Built $APP"
